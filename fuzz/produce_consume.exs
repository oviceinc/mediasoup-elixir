defmodule Fuzz.ProduceConsume do
  @moduledoc "Transport.produce/2, consume/2 and the calls to a consumer"
  use Kabeam.Target
  alias Fuzz.{Edits, Env}
  alias Mediasoup.{Consumer, Producer, Router, Transport}

  @impl true
  def setup, do: Env.start_worker()

  @impl true
  def describe(data), do: read(data)

  @impl true
  def fuzz(data) do
    {producer_options, consumer_options, priority, layers} = read(data)

    Env.with_router(fn router ->
      {:ok, transport} =
        Router.create_webrtc_transport(router, %{listenInfos: [Env.listen_info()]})

      {:ok, transport2} =
        Router.create_webrtc_transport(router, %{listenInfos: [Env.listen_info()]})

      # Uses the right producer unless an edit changed it.
      with {:ok, producer} <-
             Env.call(transport, :produce, fn ->
               Transport.produce(transport, producer_options)
             end) do
        consumer_options =
          case consumer_options do
            %{producerId: :producer} -> %{consumer_options | producerId: producer.id}
            options -> options
          end

        Env.call(producer, :read, fn ->
          Producer.dump(producer)
          Producer.get_stats(producer)
        end)

        with {:ok, consumer} <-
               Env.call(transport2, :consume, fn ->
                 Transport.consume(transport2, consumer_options)
               end) do
          Env.call(consumer, :control, fn ->
            Consumer.set_preferred_layers(consumer, layers)
            Consumer.set_priority(consumer, priority)
            Consumer.request_key_frame(consumer)
            Consumer.unset_priority(consumer)
          end)

          Env.call(consumer, :read, fn ->
            Consumer.dump(consumer)
            Consumer.get_stats(consumer)
          end)
        end
      end

      Env.call(router, :read, fn -> Router.dump(router) end)
    end)
  end

  defp read(data) do
    {kind, data} = Kabeam.Data.member(data, [:video, :audio])
    template = if kind == :video, do: Env.video_producer(), else: Env.audio_producer()
    {producer, data} = Edits.apply(data, template)

    {consumer, data} =
      Edits.apply(data, %{
        producerId: :producer,
        rtpCapabilities: Env.rtp_capabilities(),
        paused: false,
        preferredLayers: %{spatialLayer: 1, temporalLayer: 1},
        enableRtx: true,
        ignoreDtx: false,
        pipe: false,
        mid: "0"
      })

    {priority, data} = Kabeam.Data.member(data, [1, 0, 255, 256, -1, nil, "1"])
    {layers, _} = Edits.apply(data, %{spatialLayer: 1, temporalLayer: 1}, 2)
    {producer, consumer, priority, layers}
  end
end
