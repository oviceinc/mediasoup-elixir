defmodule Fuzz.TransportOptions do
  @moduledoc "Creates and connects the three kinds of transports"
  use Kabeam.Target
  alias Fuzz.{Edits, Env}
  alias Mediasoup.{PipeTransport, Router, WebRtcServer, WebRtcTransport, Worker}

  @impl true
  def setup, do: Env.start_worker()

  @impl true
  def describe(data), do: read(data)

  @impl true
  def fuzz(data) do
    {kind, options, connect, bitrate} = read(data)

    Env.with_router(fn router ->
      case create(kind, router, options) do
        {:ok, transport} ->
          Env.call(transport, :connect, fn -> transport.__struct__.connect(transport, connect) end)

          control(transport, bitrate)

          Env.call(transport, :read, fn ->
            # `PlainTransport` has neither `dump/1` nor the `Transport` protocol.
            unless kind == :plain, do: transport.__struct__.dump(transport)
            transport.__struct__.get_stats(transport)
            transport.__struct__.sctp_parameters(transport)
          end)

        _ ->
          :ok
      end
    end)
  end

  # Another process may close the server before the router uses it.
  defp create(kind, router, options) when kind in [:server, :closed_server] do
    {:ok, server} =
      Worker.create_webrtc_server(Env.worker(), %WebRtcServer.Options{
        listen_infos: [Env.listen_info()]
      })

    if kind == :closed_server, do: Env.close(server)

    try do
      create(:webrtc, router, Map.put(options, :webrtcServer, server))
    after
      Env.close(server)
    end
  end

  defp create(kind, router, options) when kind in [:webrtc, :webrtc_ips] do
    Env.call(router, :create_webrtc_transport, fn ->
      Router.create_webrtc_transport(router, options)
    end)
  end

  defp create(:plain, router, options) do
    Env.call(router, :create_plain_transport, fn ->
      Router.create_plain_transport(router, options)
    end)
  end

  defp create(:pipe, router, options) do
    Env.call(router, :create_pipe_transport, fn ->
      Router.create_pipe_transport(router, struct(PipeTransport.Options, options))
    end)
  end

  defp control(%WebRtcTransport{} = transport, bitrate) do
    Env.call(transport, :control, fn ->
      WebRtcTransport.set_max_incoming_bitrate(transport, bitrate)
      WebRtcTransport.set_max_outgoing_bitrate(transport, bitrate)
      WebRtcTransport.restart_ice(transport)
    end)
  end

  defp control(_transport, _bitrate), do: :ok

  defp read(data) do
    {kind, data} =
      Kabeam.Data.member(data, [:webrtc, :webrtc_ips, :plain, :pipe, :server, :closed_server])

    {options, data} = Edits.apply(data, options(kind))
    {connect, data} = Edits.apply(data, connect(kind), 3)
    {bitrate, _} = Kabeam.Data.member(data, [0, 1, 30_000, 4_294_967_295, 4_294_967_296, -1, nil])
    {kind, options, connect, bitrate}
  end

  defp options(:webrtc) do
    Map.merge(sctp(), %{
      listenInfos: [Env.listen_info("udp"), Env.listen_info("tcp")],
      initialAvailableOutgoingBitrate: 600_000
    })
  end

  defp options(kind) when kind in [:server, :closed_server],
    do: Map.put(sctp(), :initialAvailableOutgoingBitrate, 600_000)

  defp options(:webrtc_ips) do
    Map.merge(sctp(), %{
      listenIps: [%{ip: "127.0.0.1", announcedIp: "9.9.9.1"}, "127.0.0.1"],
      enableUdp: true,
      enableTcp: true,
      preferUdp: true
    })
  end

  defp options(:plain) do
    Map.merge(sctp(), %{
      listenInfo: Env.listen_info(),
      rtcpListenInfo: Env.listen_info(),
      rtcpMux: false,
      comedia: false,
      enableSrtp: true
    })
  end

  defp options(:pipe) do
    %{
      listen_info: Env.listen_info(),
      enable_sctp: true,
      max_send_message_size: 262_144,
      max_receive_message_size: 262_144,
      sctp_send_buffer_size: 262_144,
      enable_rtx: true,
      enable_srtp: true
    }
  end

  defp connect(kind) when kind in [:webrtc, :webrtc_ips, :server, :closed_server] do
    %{
      dtlsParameters: %{
        role: "client",
        fingerprints: [
          %{
            algorithm: "sha-256",
            value:
              "82:5A:68:3D:36:C3:0A:DE:AF:E7:32:43:D2:88:83:57:AC:2D:65:E5:80:C4:B6:FB:AF:1A:A0:21:9F:6D:0C:AD"
          }
        ]
      }
    }
  end

  defp connect(_) do
    %{
      ip: "127.0.0.1",
      port: 9999,
      rtcpPort: 9998,
      srtpParameters: %{
        cryptoSuite: "AES_CM_128_HMAC_SHA1_80",
        keyBase64: "ZnQ3eWJraDg0d3ZoYzM5cXN1Y2pnaHU5NWxrZTVv"
      }
    }
  end

  defp sctp do
    %{
      enableSctp: true,
      maxSendMessageSize: 262_144,
      maxReceiveMessageSize: 262_144,
      sctpSendBufferSize: 262_144,
      sctpPerStreamSendQueueLimit: 262_144,
      sctpMaxReceiverWindowBufferSize: 262_144,
      sctpDefaultStreamBufferedAmountLowThreshold: 0
    }
  end
end
