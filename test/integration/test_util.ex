defmodule Mediasoup.TestUtil do
  @moduledoc """
  Test utilities
  """
  import ExUnit.Assertions

  def worker_leak_setup_all(_context \\ %{}) do
    with_leakcheck =
      ExUnit.configuration() |> Keyword.fetch!(:include) |> Enum.member?(:leakcheck)

    if with_leakcheck do
      {:ok, registry} = Registry.start_link(keys: :duplicate, name: Mediasoup.Worker.Registry)

      ExUnit.Callbacks.on_exit(fn ->
        ref = Process.monitor(registry)
        assert_receive {:DOWN, ^ref, _, _, _}, 1000
      end)
    end

    :ok
  end

  def verify_worker_leak_on_exit!(_context \\ %{}) do
    with_leakcheck =
      ExUnit.configuration() |> Keyword.fetch!(:include) |> Enum.member?(:leakcheck)

    if with_leakcheck do
      ExUnit.Callbacks.on_exit(fn ->
        for {pid, _value} <- Registry.lookup(Mediasoup.Worker.Registry, :id) do
          ref = Process.monitor(pid)
          assert_receive {:DOWN, ^ref, _, _, _}, 1000
        end

        assert_worker_count(0)
      end)
    end

    :ok
  end

  # The native on_close callback can run after the worker process exits.
  def assert_worker_count(expected) do
    wait_for_worker_count(expected, System.monotonic_time(:millisecond) + 1_000)
  end

  defp wait_for_worker_count(expected, deadline) do
    count = Mediasoup.Worker.worker_count()

    if count != expected and System.monotonic_time(:millisecond) < deadline do
      Process.sleep(5)
      wait_for_worker_count(expected, deadline)
    else
      assert count === expected
    end
  end
end
