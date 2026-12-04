defmodule Bitblocks.ExportPublicArtifactsTest do
  @moduledoc """
  `scripts/export_public_artifacts.sh` (docs/SPIN_DOWN.md) exports the headers,
  vectors and Bitcom snapshots before the spin-down, and must fail loudly on any
  check. Its `--self-test` runs the verification helpers offline on a tiny made-up
  chain: a good one passes, and a gap, a short count, a wrong hash, a broken link,
  an unverified header, a hash above its bits, a missing height, a tampered .bin,
  a wrong snapshot sha256 and an empty snapshot list are each refused.

  Skipped when `python3` isn't on PATH; CI installs it.
  """
  use ExUnit.Case, async: true

  @python System.find_executable("python3")
  if is_nil(@python), do: @moduletag(skip: "python3 is not on PATH")

  @script "scripts/export_public_artifacts.sh"

  test "the self-test passes, and each bad chain is refused" do
    {output, status} = System.cmd("bash", [@script, "--self-test"], stderr_to_stdout: true)

    assert status == 0, output
    assert output =~ "SELF-TEST OK"

    for mode <- ~w(gap short badhash badlink unverified badpow missing) do
      assert output =~ "self-test: #{mode} refused: FAIL:", "#{mode} was not refused:\n#{output}"
    end

    assert output =~ "tampered bin refused: FAIL:"
    assert output =~ "wrong sha256 refused: FAIL:"
  end

  test "with no output directory it prints its usage and fails" do
    {output, status} = System.cmd("bash", [@script], stderr_to_stdout: true)

    assert status != 0
    assert output =~ "--self-test"
  end
end
