defmodule Mediasoup.RegressionTest do
  use ExUnit.Case

  import Mediasoup.TestUtil
  setup_all :worker_leak_setup_all
  setup :verify_worker_leak_on_exit!

  alias Mediasoup.{DataProducer, PipeTransport, Router, WebRtcServer, WebRtcTransport, Worker}

  @listen_info %{protocol: :udp, ip: "127.0.0.1", exposeInternalIp: false}

  setup do
    {:ok, worker} = Worker.start_link()
    {:ok, router} = Worker.create_router(worker, %{mediaCodecs: media_codecs()})
    on_exit(fn -> if Process.alive?(worker), do: Worker.close(worker) end)
    %{worker: worker, router: router}
  end

  describe "events from the worker" do
    test "WebRtcTransport reports ICE changes", %{router: router} do
      {:ok, transport} = Router.create_webrtc_transport(router, %{listenInfos: [@listen_info]})
      WebRtcTransport.event(transport, self())

      connect_ice(transport)

      assert_receive {:on_ice_state_change, "completed"}, 1000
      assert_receive {:on_ice_selected_tuple_change, %{"protocol" => "udp"}}, 1000
    end

    test "PipeTransport reports SCTP changes", %{router: router} do
      options = %PipeTransport.Options{listen_info: @listen_info, enable_sctp: true}
      {:ok, a} = Router.create_pipe_transport(router, options)
      {:ok, b} = Router.create_pipe_transport(router, options)
      PipeTransport.event(a, self())

      {:ok} =
        PipeTransport.connect(a, %{ip: "127.0.0.1", port: PipeTransport.tuple(b).local_port})

      {:ok} =
        PipeTransport.connect(b, %{ip: "127.0.0.1", port: PipeTransport.tuple(a).local_port})

      # The first data producer starts the association.
      {:ok, _} =
        PipeTransport.produce_data(a, %DataProducer.Options{
          sctp_stream_parameters: %{streamId: 1, ordered: true}
        })

      # In order, so "connected" is the last one.
      assert_receive {:on_sctp_state_change, "connected"}, 3000
      {:messages, messages} = Process.info(self(), :messages)
      assert Enum.all?(messages, &(&1 == {:on_sctp_state_change, "connecting"}))
      for _ <- messages, do: assert_received({:on_sctp_state_change, "connecting"})
      refute_receive {:on_sctp_state_change, _}
    end
  end

  describe "a router and its other transports survive" do
    setup %{router: router} do
      {:ok, transport} = Router.create_webrtc_transport(router, %{listenInfos: [@listen_info]})
      %{transport: transport}
    end

    test "an invalid option", %{router: router, transport: transport} do
      assert_raise ErlangError, ~r/max_send_message_size/, fn ->
        Router.create_webrtc_transport(router, %{
          listenInfos: [@listen_info],
          maxSendMessageSize: "x"
        })
      end

      refute Router.closed?(router)
      refute WebRtcTransport.closed?(transport)
    end

    test "a closed WebRtcServer", %{worker: worker, router: router, transport: transport} do
      {:ok, server} =
        Worker.create_webrtc_server(worker, %WebRtcServer.Options{listen_infos: [@listen_info]})

      WebRtcServer.close(server)

      assert {:error, :terminated} =
               Router.create_webrtc_transport(router, %{webrtcServer: server})

      refute Router.closed?(router)
      refute WebRtcTransport.closed?(transport)
    end
  end

  describe "errors are returned at once" do
    test "when the NIF rejects the options", %{worker: worker} do
      assert {:error, message} =
               Worker.create_webrtc_server(worker, %WebRtcServer.Options{listen_infos: []})

      assert message =~ "listen info"
    end

    test "when the mediasoup crate panics", %{router: router} do
      {:ok, transport} = Router.create_webrtc_transport(router, %{listenInfos: [@listen_info]})

      options = %{
        kind: "audio",
        rtpParameters: %{
          mid: "AUDIO",
          codecs: [
            %{
              mimeType: "audio/opus",
              payloadType: 111,
              clockRate: 48_000,
              channels: 2,
              parameters: %{},
              rtcpFeedback: []
            }
          ],
          headerExtensions: [%{uri: "urn:example:unknown", id: 3, encrypt: false}],
          encodings: [%{ssrc: 1111}],
          rtcp: %{cname: "FOOBAR", reducedSize: true}
        }
      }

      assert {:error, "mediasoup panicked: Invalid RTP extension header URI"} =
               WebRtcTransport.produce(transport, options)

      # The transport is still usable.
      assert {:ok, _} =
               WebRtcTransport.produce(
                 transport,
                 put_in(options, [:rtpParameters, :headerExtensions], [])
               )
    end
  end

  defp media_codecs do
    [
      %{
        kind: "audio",
        mimeType: "audio/opus",
        clockRate: 48_000,
        channels: 2,
        parameters: %{},
        rtcpFeedback: []
      }
    ]
  end

  # Sends the STUN binding request of an ICE controlling peer that nominates the pair.
  defp connect_ice(transport) do
    %{"usernameFragment" => ufrag, "password" => password} =
      WebRtcTransport.ice_parameters(transport)

    [%{"port" => port}] = WebRtcTransport.ice_candidates(transport)

    attributes =
      IO.iodata_to_binary([
        stun_attribute(0x0006, ufrag <> ":peer"),
        stun_attribute(0x0024, <<1::32>>),
        stun_attribute(0x802A, <<1::64>>),
        stun_attribute(0x0025, "")
      ])

    id = :crypto.strong_rand_bytes(12)
    # The length includes MESSAGE-INTEGRITY for its HMAC, and FINGERPRINT for its CRC.
    message = fn length ->
      <<1::16, length::16, 0x2112A442::32, id::binary, attributes::binary>>
    end

    size = byte_size(attributes)
    hmac = :crypto.mac(:hmac, :sha, password, message.(size + 24))
    signed = message.(size + 32) <> stun_attribute(0x0008, hmac)
    fingerprint = Bitwise.bxor(:erlang.crc32(signed), 0x5354554E)

    {:ok, socket} = :gen_udp.open(0, [:binary, active: false, ip: {127, 0, 0, 1}])
    packet = signed <> stun_attribute(0x8028, <<fingerprint::32>>)
    :ok = :gen_udp.send(socket, {127, 0, 0, 1}, port, packet)
    assert {:ok, _} = :gen_udp.recv(socket, 0, 1000)
  end

  defp stun_attribute(type, value) do
    padding = rem(4 - rem(byte_size(value), 4), 4)
    <<type::16, byte_size(value)::16, value::binary, 0::size(padding)-unit(8)>>
  end
end
