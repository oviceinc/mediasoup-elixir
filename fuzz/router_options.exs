defmodule Fuzz.RouterOptions do
  @moduledoc "Worker.create_router/2, update_settings/2, create_webrtc_server/2, Router.can_consume?/3"
  use Kabeam.Target
  alias Fuzz.{Edits, Env}
  alias Mediasoup.{Router, Worker, WebRtcServer}
  alias Mediasoup.WebRtcTransport

  @impl true
  def setup, do: Env.start_worker()

  @impl true
  def describe(data), do: options(data)

  @impl true
  def fuzz(data) do
    {what, options, id} = options(data)
    worker = Env.worker()

    case what do
      :router ->
        case Env.call(worker, :create_router, fn -> Worker.create_router(worker, options) end) do
          {:ok, router} ->
            Env.call(router, :read, fn ->
              %{} = Router.rtp_capabilities(router)
              %{} = Router.dump(router)
            end)

            Env.close(router)

          _ ->
            :ok
        end

      :settings ->
        Env.call(worker, :update_settings, fn -> Worker.update_settings(worker, options) end)
        Worker.update_settings(worker, %{logLevel: :none})

      :server ->
        options = struct(WebRtcServer.Options, options)

        case Env.call(worker, :create_webrtc_server, fn ->
               Worker.create_webrtc_server(worker, options)
             end) do
          {:ok, server} ->
            Env.call(server, :read, fn -> WebRtcServer.dump(server) end)
            Env.close(server)

          _ ->
            :ok
        end

      :can_consume ->
        Env.with_router(fn router ->
          {:ok, transport} =
            Router.create_webrtc_transport(router, %{listenInfos: [Env.listen_info()]})

          {:ok, producer} = WebRtcTransport.produce(transport, Env.audio_producer())
          id = id || producer.id
          Env.call(router, :can_consume, fn -> Router.can_consume?(router, id, options) end)
        end)
    end
  end

  defp options(data) do
    {what, data} = Kabeam.Data.member(data, [:router, :settings, :server, :can_consume])

    options =
      case what do
        :router -> %{mediaCodecs: Env.media_codecs()}
        :settings -> %{logLevel: "warn", logTags: ["info", "ice", "rtp"]}
        :server -> %{listen_infos: [Env.listen_info("udp"), Env.listen_info("tcp")]}
        :can_consume -> Env.rtp_capabilities()
      end

    {options, data} = Edits.apply(data, options)
    # `nil` stands for the producer that exists.
    {id, _} = Kabeam.Data.member(data, [nil, "", "x", 1, "00000000-0000-4000-8000-000000000000"])
    {what, options, id}
  end
end
