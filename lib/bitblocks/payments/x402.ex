defmodule Bitblocks.Payments.X402 do
  @moduledoc """
  x402 payments for the AI crawler 402, through x402_ex (docs/STRIPE.md).

  An AI crawler over its family's budget (`BitblocksWeb.Plugs.RateLimiter`)
  can pay for the one request it made: the 402 carries a `PAYMENT-REQUIRED`
  offer, and a retry with a `PAYMENT-SIGNATURE` header is verified and settled
  by the facilitator, claimed exactly once in `x402_payments`
  (`Bitblocks.Payments.X402Guard`), recorded in Stripe, and served.

  ## Configuration

  Off unless set (`config/runtime.exs`):

      config :bitblocks, Bitblocks.Payments.X402,
        enabled: true,                 # X402_ENABLED
        network: "eip155:84532",       # X402_NETWORK, Base Sepolia by default
        pay_to: "0x…",                 # X402_PAY_TO, our Stripe deposit address
        price_atomic: 10_000,          # X402_PRICE_ATOMIC, 0.01 USDC
        facilitator: "x402org",        # X402_FACILITATOR: x402org (testnet) or cdp (Base mainnet)
        paid_per_ip_per_minute: 30,     # X402_PAID_PER_IP_PER_MINUTE
        paid_site_per_minute: 600       # X402_PAID_SITE_PER_MINUTE

  `enabled: true` takes effect only with a `pay_to`, on a network whose USDC
  x402_ex knows (Base `eip155:8453`, Base Sepolia `eip155:84532`); otherwise
  `enabled?/0` is false and the crawler 402 is unchanged.

  The facilitator is `"x402org"` (x402.org, testnet only) or `"cdp"`
  (Coinbase Developer Platform, Base mainnet only). `cdp` signs each request
  with the CDP API key in `CDP_API_KEY_ID` and `CDP_API_KEY_SECRET`, read
  from the environment on every call inside 0-arity functions, never held in
  config. `cdp` on any network but Base mainnet, or without both variables,
  keeps payments off (`status/0`). Which claim forms CDP accepts is
  unconfirmed until one live `/verify` call with the real key succeeds
  (docs/STRIPE.md, "x402 live mode").

  The Stripe key is chosen by network: Base Sepolia records with
  `STRIPE_SANDBOX_SECRET_KEY`, Base mainnet with `STRIPE_SECRET_KEY`. Each is
  read from the environment when a payment is recorded, inside a 0-arity
  function, so it never sits in config, an argument list or a log.
  """

  alias Bitblocks.Payments.X402Guard

  @app "bitblocks"
  @sepolia "eip155:84532"
  @base "eip155:8453"
  @default_price_atomic 10_000
  @default_paid_per_ip 30
  @default_paid_site 600

  @cdp_env ["CDP_API_KEY_ID", "CDP_API_KEY_SECRET"]

  @stripe_key_env %{@sepolia => "STRIPE_SANDBOX_SECRET_KEY", @base => "STRIPE_SECRET_KEY"}

  @deposit_url "https://api.stripe.com/v1/crypto/deposit_addresses"
  # docs.stripe.com/payments/machine/x402 (read 2026-11-18): the live section
  # creates the deposit address with 2026-05-27.preview, the sandbox section
  # with 2026-07-29.preview.
  @deposit_version_live "2026-05-27.preview"
  @deposit_version_sandbox "2026-07-29.preview"

  @doc "The app name on every claim row, and in the x402 scope."
  def app, do: @app

  @doc """
  True when payments are switched on and can be taken: enabled, a deposit
  address set, a network whose USDC x402_ex knows, and a facilitator that
  can settle on it.
  """
  @spec enabled?() :: boolean()
  def enabled?, do: status() == :ok

  @doc """
  Why payments are off, or `:ok`. For the boot log and `Release.x402_status/0`.
  """
  @spec status() ::
          :ok
          | :disabled
          | :no_pay_to
          | :unknown_network
          | :unsupported_facilitator
          | :cdp_needs_base_mainnet
          | :cdp_keys_missing
  def status do
    cond do
      config(:enabled, false) != true -> :disabled
      pay_to() in [nil, ""] -> :no_pay_to
      not match?({:ok, _}, X402.Scheme.ExactEvm.usdc(network())) -> :unknown_network
      true -> facilitator_status()
    end
  end

  # Whether the configured facilitator can take payment on this network.
  defp facilitator_status do
    case config(:facilitator, "x402org") do
      "x402org" -> :ok
      "cdp" -> cdp_status()
      {module, _opts} when is_atom(module) -> :ok
      _ -> :unsupported_facilitator
    end
  end

  defp cdp_status do
    cond do
      network() != @base -> :cdp_needs_base_mainnet
      cdp_env_missing() != [] -> :cdp_keys_missing
      true -> :ok
    end
  end

  @doc "The CDP API key variables that are unset or empty, by name; never their values."
  @spec cdp_env_missing() :: [String.t()]
  def cdp_env_missing, do: Enum.filter(@cdp_env, &(System.get_env(&1) in [nil, ""]))

  @doc """
  What stands between this config and taking a payment, each in plain words
  naming the variable to set; empty when nothing does. For
  `Release.x402_status/0`. Names variables, never values.
  """
  @spec missing() :: [String.t()]
  def missing do
    key_env = stripe_key_env()

    [
      config(:enabled, false) != true &&
        "X402_ENABLED is not true (set it to true to offer payment on the 402)",
      pay_to() in [nil, ""] &&
        "X402_PAY_TO is not set (create the deposit address with " <>
          "Release.x402_create_deposit_address/1, then set it)",
      not match?({:ok, _}, X402.Scheme.ExactEvm.usdc(network())) &&
        "X402_NETWORK #{inspect(network())} has no USDC x402_ex knows " <>
          "(eip155:84532 Base Sepolia, or eip155:8453 Base)",
      System.get_env(key_env) in [nil, ""] &&
        "#{key_env} is not set (payments would settle but not be recorded in Stripe " <>
          "until it is; x402_reconcile/0 records them later)",
      (network() == @base and config(:facilitator, "x402org") == "x402org") &&
        "Base mainnet needs X402_FACILITATOR=cdp; the x402.org facilitator settles testnet only",
      facilitator_status() == :unsupported_facilitator &&
        "X402_FACILITATOR #{inspect(config(:facilitator, nil))} is not supported " <>
          "(use x402org on Base Sepolia, or cdp on Base mainnet)",
      (cdp?() and network() != @base) &&
        "X402_FACILITATOR=cdp settles on Base mainnet (eip155:8453) only, and " <>
          "X402_NETWORK is #{inspect(network())}; use x402org for Base Sepolia"
    ]
    |> Enum.concat(cdp_env_lines())
    |> Enum.filter(&is_binary/1)
  end

  defp cdp_env_lines do
    if cdp?(),
      do: Enum.map(cdp_env_missing(), &"#{&1} is not set (X402_FACILITATOR=cdp needs it)"),
      else: []
  end

  @doc """
  What to know that doesn't keep payments off, in plain words. For
  `Release.x402_status/0`.
  """
  @spec notes() :: [String.t()]
  def notes do
    if cdp?() do
      [
        "CDP's accepted claim form is unconfirmed until one live /verify call with the " <>
          "real key succeeds (an isValid: false answer is enough; a 401 means the token " <>
          "was refused): Release.x402_cdp_verify_check(apply: true) makes it; record the " <>
          "result in x402_ex's docs/SPEC_NOTES.md"
      ]
    else
      []
    end
  end

  defp cdp?, do: config(:facilitator, "x402org") == "cdp"

  @doc "The facilitator in use, by name."
  def facilitator_name do
    case config(:facilitator, "x402org") do
      "x402org" -> "x402org (https://x402.org/facilitator, testnet)"
      "cdp" -> "cdp (Coinbase Developer Platform, Base mainnet)"
      {module, _opts} -> inspect(module)
      other -> "#{inspect(other)} (not supported)"
    end
  end

  @doc "The CAIP-2 network offered (default Base Sepolia, `eip155:84532`)."
  def network, do: config(:network, @sepolia)

  @doc "The deposit address every offer pays."
  def pay_to, do: config(:pay_to, nil)

  @doc "The price of one request over the budget, in USDC atomic units (10,000 = 0.01 USDC)."
  def price_atomic, do: config(:price_atomic, @default_price_atomic)

  @doc "The price in USDC, as text (\"0.01\")."
  def price_usdc do
    atomic = price_atomic()
    frac = atomic |> rem(1_000_000) |> Integer.to_string() |> String.pad_leading(6, "0")
    # Two places for a whole number of cents (x402_ex records only those), six otherwise.
    frac = if String.ends_with?(frac, "0000"), do: binary_part(frac, 0, 2), else: frac
    "#{div(atomic, 1_000_000)}.#{frac}"
  end

  @doc "A human name for the network."
  def network_name(@sepolia), do: "Base Sepolia (testnet)"
  def network_name(@base), do: "Base"
  def network_name(other), do: other

  @doc "Paid attempts a minute from one IP (each costs a facilitator call)."
  def paid_per_ip_per_minute, do: config(:paid_per_ip_per_minute, @default_paid_per_ip)

  @doc "Paid attempts a minute site-wide, from every caller together."
  def paid_site_per_minute, do: config(:paid_site_per_minute, @default_paid_site)

  @doc """
  The offer for one request: the configured price, network and deposit
  address, for this exact URL (path and query), so a payment for one URL
  isn't spent on another.
  """
  @spec offer(Plug.Conn.t()) :: X402.Offer.t()
  def offer(%Plug.Conn{} = conn) do
    {:ok, usdc} = X402.Scheme.ExactEvm.usdc(network())

    X402.Offer.new!(%{
      amount: price_atomic(),
      network: network(),
      asset: usdc.asset,
      extra: usdc.extra,
      pay_to: pay_to(),
      resource: resource_url(conn),
      description: "One request over the AI crawler budget",
      max_timeout_seconds: 60
    })
  end

  defp resource_url(conn) do
    query = if conn.query_string in [nil, ""], do: "", else: "?" <> conn.query_string
    BitblocksWeb.Endpoint.url() <> conn.request_path <> query
  end

  @doc """
  Runs `X402.handle/2` for this request with our offer, scope, facilitator,
  guard and Stripe recording.
  """
  @spec handle(Plug.Conn.t()) :: X402.result()
  def handle(%Plug.Conn{} = conn) do
    offer = offer(conn)

    X402.handle(conn,
      offer: offer,
      scope: [app: @app, pay_to: pay_to()],
      facilitator: facilitator(),
      replay_guard: {X402Guard, []},
      on_settled: &record_in_stripe/1
    )
  end

  @doc "The `PAYMENT-REQUIRED` header value for this request's offer."
  @spec challenge(Plug.Conn.t()) :: String.t()
  def challenge(conn),
    do: X402.Offer.challenge_header(offer(conn), "PAYMENT-SIGNATURE header is required")

  @doc false
  # on_settled: what X402.handle/2 gives it, recorded as a PaymentIntent.
  def record_in_stripe(settled) do
    X402.Stripe.record(stripe_secret(settled.offer.network), settled, stripe_opts())
  end

  @doc """
  Records settled payments that have no PaymentIntent yet (a Stripe outage
  during the request). Safe to repeat: Stripe's idempotency key is the
  transaction hash. Run every 10 minutes by `Bitblocks.Workers.X402ReconcileWorker`.

  Returns x402_ex's `{:ok, %{recorded: [...], failed: [...]}}`, or
  `{:ok, :disabled}` when payments are off and nothing was looked at.
  """
  @spec reconcile(keyword()) :: {:ok, map() | :disabled} | {:error, term()}
  def reconcile(opts \\ []) do
    if enabled?() or Keyword.get(opts, :force, false) do
      X402.Reconciler.record_unrecorded(
        {X402Guard, []},
        stripe_secret(network()),
        limit: Keyword.get(opts, :limit, 100),
        stripe_opts: stripe_opts()
      )
    else
      {:ok, :disabled}
    end
  end

  # The key for this network, read only when Stripe is called. Base Sepolia
  # is the sandbox; Base mainnet is live. x402_ex refuses a live key on
  # Sepolia and a test key on mainnet.
  defp stripe_secret(network) do
    env = Map.get(@stripe_key_env, network, "STRIPE_SANDBOX_SECRET_KEY")
    fn -> System.get_env(env) || "" end
  end

  @doc "The environment variable whose key records payments on `network`."
  def stripe_key_env(network \\ network()),
    do: Map.get(@stripe_key_env, network, "STRIPE_SANDBOX_SECRET_KEY")

  # Test seam only: req_options are refused by x402_ex unless config/test.exs
  # allows them.
  defp stripe_opts, do: config(:stripe_opts, [])

  @doc false
  # The {adapter, opts} handed to X402.handle/2; public for tests.
  def facilitator do
    case config(:facilitator, "x402org") do
      "x402org" ->
        {X402.Facilitator.X402Org, config(:facilitator_opts, [])}

      "cdp" ->
        # Fail closed and loud: CDP settles Base mainnet only, and status/0
        # keeps payments off anywhere else.
        if network() != @base do
          raise ArgumentError,
                "X402_FACILITATOR cdp settles on Base mainnet (eip155:8453) only, " <>
                  "not #{inspect(network())}"
        end

        cdp_facilitator()

      {module, opts} when is_atom(module) ->
        {module, opts}

      other ->
        # Fail closed and loud: an unknown facilitator name would otherwise
        # take money nowhere.
        raise ArgumentError,
              "X402_FACILITATOR #{inspect(other)} is not supported; use x402org or cdp"
    end
  end

  # x402_ex's documented config: both read on every call, so the secret never
  # sits in config, an argument list or a crash report. Each closure holds
  # only the variable's name (`:erlang.fun_info/2` shows nothing more), and
  # x402_ex builds the signing key per call, so no parsed key is cached.
  # `:facilitator_opts` is the Req.Test seam, honoured by x402_ex only where
  # config/test.exs allows req_options.
  defp cdp_facilitator do
    {X402.Facilitator.CDP,
     [
       key_id: fn -> System.fetch_env!("CDP_API_KEY_ID") end,
       key_secret: fn -> System.fetch_env!("CDP_API_KEY_SECRET") end
     ] ++ config(:facilitator_opts, [])}
  end

  # ---------------------------------------------------------------------------
  # The live /verify check: the step before mainnet.

  @burn "0x000000000000000000000000000000000000dEaD"

  @doc """
  Sends one `/verify` to CDP with a throwaway authorization, to learn whether
  CDP accepts x402_ex's JWT (docs/STRIPE.md, "x402 live mode"). Which claim
  forms CDP accepts is unconfirmed until this is accepted.

  Dry run by default: says what it would send and which variables it reads,
  and sends nothing. With `apply: true`, it calls
  `X402.Facilitator.CDP.verify/2` once with an authorization signed by no one
  (a zero signature, from and to a burn address), which can never settle;
  `/verify` is read-only either way. Returns:

    * `{:ok, :token_accepted, reason}`: CDP answered (an `isValid: false` is
      expected), so it accepted the token and the claim forms are confirmed.
    * `{:error, :token_refused}`: a 401 or 403, CDP refused the token.
    * `{:error, {:not_configured, names}}`: a CDP variable is unset.
    * `{:error, other}`: anything else, as x402_ex names it (`:timeout`,
      `:unavailable`, `:invalid_config`, `{:http_status, status}`, …).

  Always Base mainnet, whatever `X402_NETWORK` says: it checks the key, not
  the deployment. Never returns, logs or prints a key or the token.
  """
  @spec cdp_verify_check(keyword()) ::
          {:dry_run, map()} | {:ok, :token_accepted, String.t()} | {:error, term()}
  def cdp_verify_check(opts \\ []) do
    cond do
      cdp_env_missing() != [] ->
        {:error, {:not_configured, cdp_env_missing()}}

      Keyword.get(opts, :apply, false) ->
        send_verify_check()

      true ->
        {:dry_run,
         %{
           url: X402.Facilitator.CDP.url() <> "/verify",
           network: @base,
           reads: @cdp_env,
           payload: "a throwaway authorization with a zero signature, which cannot settle"
         }}
    end
  end

  defp send_verify_check do
    {:ok, usdc} = X402.Scheme.ExactEvm.usdc(@base)
    now = System.os_time(:second)

    offer =
      X402.Offer.new!(%{
        amount: price_atomic(),
        network: @base,
        asset: usdc.asset,
        extra: usdc.extra,
        pay_to: @burn,
        resource: BitblocksWeb.Endpoint.url() <> "/pricing",
        description: "bitblocks CDP auth check (cannot settle)",
        max_timeout_seconds: 60
      })

    requirements = X402.Offer.requirements(offer)

    payload = %{
      "x402Version" => X402.Offer.x402_version(),
      "resource" => %{"url" => offer.resource, "description" => offer.description},
      "accepted" => requirements,
      "payload" => %{
        "signature" => "0x" <> String.duplicate("00", 65),
        "authorization" => %{
          "from" => @burn,
          "to" => @burn,
          "value" => to_string(offer.amount),
          "validAfter" => Integer.to_string(now - 60),
          "validBefore" => Integer.to_string(now + 60),
          "nonce" => "0x" <> Base.encode16(:crypto.strong_rand_bytes(32), case: :lower)
        }
      }
    }

    request = %{
      "x402Version" => X402.Offer.x402_version(),
      "paymentPayload" => payload,
      "paymentRequirements" => requirements
    }

    {module, config} = cdp_facilitator()

    case module.verify(request, config) do
      {:error, {:rejected, reason}} -> {:ok, :token_accepted, reason}
      {:ok, _} -> {:ok, :token_accepted, "isValid true (unexpected for a zero signature)"}
      {:error, {:http_status, status}} when status in [401, 403] -> {:error, :token_refused}
      {:error, other} -> {:error, other}
    end
  end

  # ---------------------------------------------------------------------------
  # The deposit address: created once, off the request path.

  @doc """
  Creates the Stripe crypto deposit address that `X402_PAY_TO` holds.

  Dry run by default: says which key and request it would use, and calls
  nothing. With `apply: true`, it sends

      POST https://api.stripe.com/v1/crypto/deposit_addresses
      Stripe-Version: 2026-07-29.preview (sandbox) | 2026-05-27.preview (live)
      network=base

  as docs.stripe.com/payments/machine/x402 shows, with the key for the
  configured `X402_NETWORK` (Base Sepolia: `STRIPE_SANDBOX_SECRET_KEY`), and
  returns `{:ok, address}`. It never returns or logs the key or Stripe's
  error messages.

  Options: `network:` (Stripe's network name, default `"base"`), `apply:`,
  `key_env:` (another environment variable to read the key from),
  `stripe_version:`.
  """
  @spec create_deposit_address(keyword()) ::
          {:dry_run, map()} | {:ok, String.t()} | {:error, term()}
  def create_deposit_address(opts \\ []) do
    stripe_network = Keyword.get(opts, :network, "base")
    key_env = Keyword.get(opts, :key_env, stripe_key_env())

    with {:ok, key} <- deposit_key(key_env) do
      version = Keyword.get(opts, :stripe_version, deposit_version(key))

      plan = %{
        url: @deposit_url,
        network: stripe_network,
        stripe_version: version,
        key_env: key_env,
        key_mode: key_mode(key)
      }

      if Keyword.get(opts, :apply, false) do
        post_deposit_address(key, stripe_network, version)
      else
        {:dry_run, plan}
      end
    end
  end

  defp deposit_key(env) do
    case System.get_env(env) do
      "sk_" <> _ = key -> {:ok, key}
      "rk_" <> _ = key -> {:ok, key}
      nil -> {:error, {:key_not_set, env}}
      _ -> {:error, {:key_malformed, env}}
    end
  end

  defp key_mode(key) do
    if String.starts_with?(key, ["sk_live_", "rk_live_"]), do: :live, else: :sandbox
  end

  defp deposit_version(key) do
    if key_mode(key) == :live, do: @deposit_version_live, else: @deposit_version_sandbox
  end

  defp post_deposit_address(key, stripe_network, version) do
    req =
      Req.new(
        method: :post,
        url: @deposit_url,
        headers: [{"authorization", "Bearer " <> key}, {"stripe-version", version}],
        form: [network: stripe_network],
        retry: false,
        redirect: false,
        receive_timeout: 15_000
      )
      |> Req.merge(deposit_req_options())

    case Req.request(req) do
      {:ok, %Req.Response{status: status, body: body}} when status in 200..299 ->
        deposit_address(body)

      {:ok, %Req.Response{status: status, body: body}} ->
        {:error, {:stripe_error, status, stripe_error_code(body)}}

      {:error, %{__struct__: mod}} ->
        {:error, {:unavailable, mod}}
    end
  end

  # The test seam (a Req.Test plug), honoured only where x402_ex's own is:
  # config/test.exs. A plug anywhere else could stand in for Stripe.
  defp deposit_req_options do
    if Application.get_env(:x402_ex, :allow_req_options, false),
      do: config(:deposit_req_options, []),
      else: []
  end

  # UNCONFIRMED: Stripe's docs say "Store the returned address" without
  # showing the response body. We take a top-level "address"; anything else
  # is reported by its top-level keys only, for a person to read.
  defp deposit_address(%{"address" => "0x" <> hex = address}) when byte_size(hex) == 40,
    do: {:ok, address}

  defp deposit_address(%{} = body), do: {:error, {:unexpected_response, Map.keys(body)}}
  defp deposit_address(_), do: {:error, {:unexpected_response, []}}

  defp stripe_error_code(%{"error" => %{} = e}), do: {e["type"], e["code"]}
  defp stripe_error_code(_), do: {nil, nil}

  defp config(key, default) do
    :bitblocks
    |> Application.get_env(__MODULE__, [])
    |> Keyword.get(key, default)
  end
end
