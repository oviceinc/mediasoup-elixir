defmodule Fuzz.Env do
  @moduledoc """
  What the targets share: a worker, valid options, and the rule that they check.

  Invalid options may return an error, or raise in the caller. They must not end the
  process that they are sent to, as everything below it, such as the other transports of
  a router, would be closed as well. And there must be an answer: a lost one looks like
  `{:error, :terminated}` after the 5 seconds that `GenServer.call/2` waits.
  """
  alias Mediasoup.{Router, Worker}

  @worker __MODULE__.Worker

  defmodule Died do
    defexception [:message]
  end

  defmodule NoAnswer do
    defexception [:message]
  end

  # Normally, everything here takes a few milliseconds. This must be less than the
  # `--timeout` of kabeam, or that would hide which call it was.
  @answer_within 700

  def start_worker do
    # A crash is found by `call/2`. Its log would only hide the reports.
    Logger.configure(level: :none)
    {:ok, pid} = Worker.start_link(name: @worker)
    pid
  end

  def worker, do: Process.whereis(@worker)

  def with_router(options \\ %{mediaCodecs: media_codecs()}, fun) do
    {:ok, router} = Worker.create_router(worker(), options)

    try do
      fun.(router)
    after
      close(router)
    end
  end

  def close(%{pid: pid}) do
    GenServer.stop(pid)
  catch
    :exit, _ -> :ok
  end

  @doc """
  Runs `fun`, which sends something to `owner`, and raises if that ended `owner`, or if
  there is no answer. Returns `nil` if `fun` raised.
  """
  def call(owner, name, fun) do
    pid = if is_pid(owner), do: owner, else: owner.pid
    ref = Process.monitor(pid)

    task =
      Task.async(fn ->
        try do
          {:answer, fun.()}
        rescue
          _ -> {:answer, nil}
        end
      end)

    result =
      case Task.yield(task, @answer_within) || Task.shutdown(task, :brutal_kill) do
        {:ok, {:answer, result}} -> result
        nil -> no_answer(name)
      end

    # Asks the process, as its exit may come after the reply.
    alive? =
      try do
        :sys.get_state(pid)
        true
      catch
        :exit, _ -> false
      end

    if alive? do
      Process.demonitor(ref, [:flush])
      result
    else
      reason =
        receive do
          {:DOWN, ^ref, _, _, reason} -> reason
        after
          100 -> :unknown
        end

      died(name, reason)
    end
  end

  # One clause for each, as findings are told apart by where they are raised.
  for name <- [
        :create_router,
        :can_consume,
        :update_settings,
        :create_webrtc_server,
        :create_webrtc_transport,
        :create_plain_transport,
        :create_pipe_transport,
        :connect,
        :produce,
        :consume,
        :produce_data,
        :consume_data,
        :control,
        :read,
        :packet
      ] do
    defp died(unquote(name), reason) do
      raise Died, "#{unquote(name)} ended the process: #{Exception.format_exit(reason)}"
    end

    defp no_answer(unquote(name)) do
      raise NoAnswer, "#{unquote(name)} got no answer within #{@answer_within} ms"
    end
  end

  def listen_info(protocol \\ "udp"),
    do: %{
      protocol: protocol,
      ip: "127.0.0.1",
      announcedAddress: "9.9.9.1",
      exposeInternalIp: false
    }

  def media_codecs do
    [
      %{
        kind: "audio",
        mimeType: "audio/opus",
        clockRate: 48_000,
        channels: 2,
        parameters: %{"foo" => "bar"},
        rtcpFeedback: []
      },
      %{
        kind: "video",
        mimeType: "video/VP8",
        clockRate: 90_000,
        parameters: %{},
        rtcpFeedback: []
      },
      %{
        kind: "video",
        mimeType: "video/H264",
        preferredPayloadType: 110,
        clockRate: 90_000,
        parameters: %{
          "level-asymmetry-allowed" => 1,
          "packetization-mode" => 1,
          "profile-level-id" => "4d0032"
        },
        rtcpFeedback: [%{type: "nack", parameter: "pli"}]
      }
    ]
  end

  def audio_producer do
    %{
      kind: "audio",
      paused: false,
      rtpParameters: %{
        mid: "AUDIO",
        codecs: [
          %{
            mimeType: "audio/opus",
            payloadType: 111,
            clockRate: 48_000,
            channels: 2,
            parameters: %{"useinbandfec" => 1, "usedtx" => 1},
            rtcpFeedback: []
          }
        ],
        headerExtensions: [
          %{uri: "urn:ietf:params:rtp-hdrext:sdes:mid", id: 10, encrypt: false},
          %{uri: "urn:ietf:params:rtp-hdrext:ssrc-audio-level", id: 12, encrypt: false}
        ],
        encodings: [%{ssrc: 11_111_111, codecPayloadType: 111, dtx: true}],
        rtcp: %{cname: "FOOBAR", reducedSize: true}
      }
    }
  end

  def video_producer do
    %{
      kind: "video",
      paused: false,
      keyFrameRequestDelay: 0,
      rtpParameters: %{
        mid: "VIDEO",
        codecs: [
          %{
            mimeType: "video/H264",
            payloadType: 112,
            clockRate: 90_000,
            parameters: %{"packetization-mode" => 1, "profile-level-id" => "4d0032"},
            rtcpFeedback: [
              %{type: "nack"},
              %{type: "nack", parameter: "pli"},
              %{type: "goog-remb"}
            ]
          },
          %{
            mimeType: "video/rtx",
            payloadType: 113,
            clockRate: 90_000,
            parameters: %{"apt" => 112},
            rtcpFeedback: []
          }
        ],
        headerExtensions: [
          %{uri: "urn:ietf:params:rtp-hdrext:sdes:mid", id: 10, encrypt: false},
          %{uri: "urn:3gpp:video-orientation", id: 13, encrypt: false}
        ],
        encodings: [
          %{
            ssrc: 22_222_222,
            rtx: %{ssrc: 22_222_223},
            scalabilityMode: "L1T3",
            maxBitrate: 100_000
          },
          %{ssrc: 22_222_224, rtx: %{ssrc: 22_222_225}},
          %{rid: "r3", codecPayloadType: 112}
        ],
        rtcp: %{cname: "FOOBAR", reducedSize: true}
      }
    }
  end

  @doc "The capabilities of a router with `media_codecs/0`, so that a consumer can be made."
  def rtp_capabilities do
    case :persistent_term.get(__MODULE__, nil) do
      nil ->
        capabilities = with_router(&Router.rtp_capabilities/1)
        :persistent_term.put(__MODULE__, capabilities)
        capabilities

      capabilities ->
        capabilities
    end
  end
end
