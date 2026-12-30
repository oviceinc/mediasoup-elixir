defmodule Fuzz.DataChannel do
  @moduledoc "Transport.produce_data/2 and consume_data/2"
  use Kabeam.Target
  alias Fuzz.{Edits, Env}
  alias Mediasoup.{Router, Transport}

  @impl true
  def setup, do: Env.start_worker()

  @impl true
  def describe(data), do: read(data)

  @impl true
  def fuzz(data) do
    {producer_options, consumer_options} = read(data)

    Env.with_router(fn router ->
      options = %{listenInfos: [Env.listen_info()], enableSctp: true}
      {:ok, transport} = Router.create_webrtc_transport(router, options)
      {:ok, transport2} = Router.create_webrtc_transport(router, options)

      with {:ok, producer} <-
             Env.call(transport, :produce_data, fn ->
               Transport.produce_data(transport, producer_options)
             end) do
        consumer_options =
          case consumer_options do
            %{dataProducerId: :producer} -> %{consumer_options | dataProducerId: producer.id}
            options -> options
          end

        Env.call(transport2, :consume_data, fn ->
          Transport.consume_data(transport2, consumer_options)
        end)
      end

      Env.call(transport2, :read, fn -> Transport.dump(transport2) end)
      Env.call(router, :read, fn -> Router.dump(router) end)
    end)
  end

  defp read(data) do
    {producer, data} =
      Edits.apply(data, %{
        label: "label",
        protocol: "protocol",
        sctpStreamParameters: %{streamId: 1, ordered: false, maxRetransmits: 3}
      })

    {consumer, _} =
      Edits.apply(data, %{
        dataProducerId: :producer,
        ordered: false,
        maxPacketLifeTime: 5000,
        maxRetransmits: nil
      })

    {producer, consumer}
  end
end
