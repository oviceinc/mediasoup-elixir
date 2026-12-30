defmodule Mediasoup.FuzzTest do
  use ExUnit.Case
  # The targets have a limit of their own for each call, see fuzz/support/env.ex.
  use Kabeam.Replay, timeout: 5000
end
