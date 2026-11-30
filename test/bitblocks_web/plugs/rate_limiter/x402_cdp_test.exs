defmodule BitblocksWeb.Plugs.RateLimiter.X402CdpTest do
  @moduledoc """
  The CDP facilitator end to end, with a real key: x402_ex v0.1.3 signs each
  call, the secret never shows, and the live /verify check reads CDP's answer.
  Selection, the Base-only refusal and the status lines are in x402_test.exs.
  CDP and Stripe are Req.Test stubs: nothing leaves the test. The key is
  generated per run; no real key is ever used.
  """
  # async: false — the limiter's ETS table, app config and env vars are global.
  use BitblocksWeb.ConnCase, async: false

  import ExUnit.CaptureIO
  import ExUnit.CaptureLog

  alias Bitblocks.Payments.X402, as: Pay

  @meta_ua "Mozilla/5.0 (compatible; meta-externalagent/1.1; +https://developers.facebook.com/docs/sharing/webmasters/crawler)"
  # Obviously fake values: no real address, hash or key id.
  @pay_to "0x000000000000000000000000000000000000dEaD"
  @payer "0x000000000000000000000000000000000000bEEF"
  @tx "0x000000000000000000000000000000000000000000000000000000000000dead"
  @key_id "test-cdp-key-id"
  @base "eip155:8453"
  @cdp __MODULE__.CDP
  @stripe __MODULE__.Stripe
  @envs ["CDP_API_KEY_ID", "CDP_API_KEY_SECRET", "STRIPE_SECRET_KEY"]

  setup do
    case :ets.whereis(:rate_limiter) do
      :undefined -> :ok
      _ -> :ets.delete_all_objects(:rate_limiter)
    end

    limiter = Application.get_env(:bitblocks, BitblocksWeb.Plugs.RateLimiter)
    pay = Application.get_env(:bitblocks, Pay)
    saved = Map.new(@envs, &{&1, System.get_env(&1)})

    Application.put_env(:bitblocks, BitblocksWeb.Plugs.RateLimiter,
      max_requests: 100,
      ai_crawler_max_requests: 1
    )

    on_exit(fn ->
      Application.put_env(:bitblocks, BitblocksWeb.Plugs.RateLimiter, limiter)
      Application.put_env(:bitblocks, Pay, pay)

      for {name, value} <- saved do
        if value, do: System.put_env(name, value), else: System.delete_env(name)
      end
    end)

    # A fresh Ed25519 key in CDP's format: base64 of the seed then the public key.
    {public, seed} = :crypto.generate_key(:eddsa, :ed25519)
    secret = Base.encode64(seed <> public)

    System.put_env("CDP_API_KEY_ID", @key_id)
    System.put_env("CDP_API_KEY_SECRET", secret)
    # A bare prefix, no key: x402_ex checks only the prefix before calling the stub.
    System.put_env("STRIPE_SECRET_KEY", "rk_live_")

    Application.put_env(:bitblocks, Pay,
      enabled: true,
      network: @base,
      pay_to: @pay_to,
      price_atomic: 10_000,
      facilitator: "cdp",
      facilitator_opts: [req_options: [plug: {Req.Test, @cdp}]],
      stripe_opts: [req_options: [plug: {Req.Test, @stripe}]],
      paid_per_ip_per_minute: 30,
      paid_site_per_minute: 600
    )

    test = self()

    Req.Test.stub(@cdp, fn conn ->
      [<<"Bearer ", token::binary>>] = Plug.Conn.get_req_header(conn, "authorization")
      [h, c, sig] = String.split(token, ".")

      signed? =
        :crypto.verify(
          :eddsa,
          :none,
          h <> "." <> c,
          Base.url_decode64!(sig, padding: false),
          [public, :ed25519]
        )

      claims = Jason.decode!(Base.url_decode64!(c, padding: false))
      send(test, {:cdp, conn.host, conn.request_path, signed?, claims, token})

      case conn.request_path do
        "/platform/v2/x402/verify" ->
          Req.Test.json(conn, %{"isValid" => true, "payer" => @payer})

        "/platform/v2/x402/settle" ->
          Req.Test.json(conn, %{
            "success" => true,
            "transaction" => @tx,
            "network" => @base,
            "payer" => @payer
          })
      end
    end)

    Req.Test.stub(@stripe, fn conn ->
      send(test, {:stripe, conn.request_path})
      Req.Test.json(conn, %{"id" => "pi_test_x402"})
    end)

    %{secret: secret, seed: seed}
  end

  defp request(path, headers \\ []) do
    build_conn()
    |> put_req_header("user-agent", @meta_ua)
    |> put_req_header("x-forwarded-for", "57.141.0.9")
    |> then(fn conn ->
      Enum.reduce(headers, conn, fn {k, v}, c -> put_req_header(c, k, v) end)
    end)
    |> get(path)
  end

  defp over_budget, do: assert(request("/about").status == 200)

  defp payment(path) do
    offer = Pay.offer(Plug.Test.conn(:get, path))

    %{
      "x402Version" => 2,
      "resource" => %{"url" => offer.resource, "description" => offer.description},
      "accepted" => X402.Offer.requirements(offer),
      "payload" => %{
        "signature" => "0x" <> String.duplicate("ab", 65),
        "authorization" => %{
          "from" => @payer,
          "to" => offer.pay_to,
          "value" => offer.amount,
          "validAfter" => "1740672089",
          "validBefore" => "1740672154",
          "nonce" => "0x" <> String.duplicate("0", 63) <> "1"
        }
      }
    }
    |> X402.Codec.encode()
  end

  describe "a paid retry through CDP" do
    test "verify and settle each carry a JWT signed by our key for their path", %{secret: secret} do
      assert Pay.enabled?()
      over_budget()

      {conn, log} =
        with_log(fn -> request("/about", [{"payment-signature", payment("/about")}]) end)

      assert conn.status == 200
      assert [_] = get_resp_header(conn, "payment-response")

      for op <- ["verify", "settle"] do
        path = "/platform/v2/x402/" <> op
        assert_received {:cdp, "api.cdp.coinbase.com", ^path, true, claims, token}
        assert claims["sub"] == @key_id
        assert claims["uris"] == ["POST api.cdp.coinbase.com" <> path]
        refute log =~ token
      end

      assert_received {:stripe, "/v1/payment_intents"}
      refute log =~ secret
    end
  end

  describe "the secret stays out of sight" do
    test "not in logs, the config, the facilitator, its closures, the status or the check",
         %{secret: secret, seed: seed} do
      over_budget()

      log =
        capture_log(fn ->
          request("/about", [{"payment-signature", payment("/about")}])
          # A damaged secret logs x402_ex's refusal; it must not log the secret.
          System.put_env("CDP_API_KEY_SECRET", "not-a-cdp-key-" <> secret)
          Pay.cdp_verify_check(apply: true)
          System.put_env("CDP_API_KEY_SECRET", secret)
        end)

      {facilitator, config} = Pay.facilitator()

      closure_envs =
        for key <- [:key_id, :key_secret] do
          {:env, env} = :erlang.fun_info(config[key], :env)
          env
        end

      {_, status_io} = with_io(fn -> Bitblocks.Release.x402_status() end)
      {check, check_io} = with_io(fn -> Bitblocks.Release.x402_cdp_verify_check() end)

      seen =
        Enum.map_join(
          [
            Application.get_all_env(:bitblocks),
            Application.get_env(:bitblocks, Pay),
            {facilitator, config},
            closure_envs,
            Pay.missing(),
            Pay.notes(),
            check
          ],
          "\n",
          &inspect/1
        ) <> status_io <> check_io <> log

      refute seen =~ secret
      refute seen =~ Base.encode64(seed)
      refute seen =~ Base.encode16(seed, case: :lower)
      # The closures capture nothing: the variable names are literals.
      assert closure_envs == [[], []]
    end
  end

  describe "Release.x402_cdp_verify_check/1" do
    test "a dry run sends nothing and names only the variables" do
      output =
        capture_io(fn ->
          assert {:dry_run, plan} = Bitblocks.Release.x402_cdp_verify_check()
          assert plan.url == "https://api.cdp.coinbase.com/platform/v2/x402/verify"
          assert plan.network == @base
        end)

      assert output =~ "Dry run"
      assert output =~ "CDP_API_KEY_ID, CDP_API_KEY_SECRET"
      refute_received {:cdp, _, _, _, _, _}
    end

    test "sends one signed /verify, and isValid false means CDP accepted the token" do
      test = self()

      Req.Test.stub(@cdp, fn conn ->
        send(test, {:check, conn.request_path, Plug.Conn.get_req_header(conn, "authorization")})

        conn
        |> Plug.Conn.put_status(400)
        |> Req.Test.json(%{
          "isValid" => false,
          "invalidReason" => "invalid_exact_evm_payload_signature"
        })
      end)

      output =
        capture_io(fn ->
          capture_log(fn ->
            assert {:ok, :token_accepted, _reason} =
                     Bitblocks.Release.x402_cdp_verify_check(apply: true)
          end)
        end)

      assert output =~ "CDP accepted the token"
      assert_received {:check, "/platform/v2/x402/verify", ["Bearer " <> _]}
      refute_received {:check, _, _}
    end

    test "a 401 means CDP refused the token" do
      Req.Test.stub(@cdp, fn conn ->
        conn |> Plug.Conn.put_status(401) |> Req.Test.json(%{"errorMessage" => "unauthorized"})
      end)

      output =
        capture_io(fn ->
          capture_log(fn ->
            assert {:error, :token_refused} = Bitblocks.Release.x402_cdp_verify_check(apply: true)
          end)
        end)

      assert output =~ "CDP refused the token"
    end

    test "sends nothing without both variables" do
      System.delete_env("CDP_API_KEY_SECRET")

      output =
        capture_io(fn ->
          assert {:error, {:not_configured, ["CDP_API_KEY_SECRET"]}} =
                   Bitblocks.Release.x402_cdp_verify_check(apply: true)
        end)

      assert output =~ "CDP_API_KEY_SECRET not set"
      refute_received {:cdp, _, _, _, _, _}
    end
  end
end
