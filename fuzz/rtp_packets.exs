defmodule Fuzz.RtpPackets do
  @moduledoc "UDP packets from the network to a plain transport: RTP, RTCP, STUN and SCTP"
  use Kabeam.Target
  alias Fuzz.Env
  alias Kabeam.Data
  alias Mediasoup.{PlainTransport, Router}

  @impl true
  def setup, do: Env.start_worker()

  @impl true
  def describe(data), do: packets(data)

  @impl true
  def fuzz(data) do
    Env.with_router(fn router ->
      {:ok, transport} =
        Router.create_plain_transport(router, %{
          listenInfo: Env.listen_info(),
          rtcpMux: true,
          comedia: true,
          enableSctp: true
        })

      {:ok, producer} = PlainTransport.produce(transport, video_producer())

      {:ok, out} =
        Router.create_plain_transport(router, %{listenInfo: Env.listen_info(), rtcpMux: true})

      {:ok, _} =
        PlainTransport.consume(out, %{
          producerId: producer.id,
          rtpCapabilities: Env.rtp_capabilities()
        })

      {:ok, sink} = :gen_udp.open(0, [:binary, active: false, ip: {127, 0, 0, 1}])
      {:ok, sink_port} = :inet.port(sink)
      {:ok} = PlainTransport.connect(out, %{ip: "127.0.0.1", port: sink_port})

      {:ok, socket} = :gen_udp.open(0, [:binary, active: false, ip: {127, 0, 0, 1}])
      %{local_port: port} = PlainTransport.tuple(transport)
      %{local_port: out_port} = PlainTransport.tuple(out)

      # `out` takes RTCP from the address that it is connected to.
      for {to, packet} <- packets(data) do
        case to do
          :in -> :gen_udp.send(socket, {127, 0, 0, 1}, port, packet)
          :out -> :gen_udp.send(sink, {127, 0, 0, 1}, out_port, packet)
        end
      end

      # The answers come from the worker's thread, after the packets that it had received.
      [_ | _] = Env.call(transport, :packet, fn -> PlainTransport.get_stats(transport) end)
      [_ | _] = Env.call(out, :packet, fn -> PlainTransport.get_stats(out) end)
      :gen_udp.close(socket)
      :gen_udp.close(sink)
    end)
  end

  defp video_producer do
    put_in(Env.video_producer(), [:rtpParameters, :encodings], [
      %{ssrc: 22_222_222, rtx: %{ssrc: 22_222_223}}
    ])
  end

  defp packets(data), do: data |> Data.list(8, &packet/1) |> elem(0)

  defp packet(data) do
    {to, data} = Data.member(data, [:in, :in, :out])
    {kind, data} = Data.member(data, [:rtp, :rtp, :rtcp, :rtcp, :sctp, :raw])
    {packet, data} = packet(kind, data)
    {{to, packet}, data}
  end

  defp packet(:rtp, data) do
    {ssrc, data} = Data.member(data, [22_222_222, 22_222_223, 11_111_111, 0])
    {type, data} = Data.member(data, [112, 113, 111, 0])
    {<<flags, seq::16>>, data} = bytes(data, 3)
    {extension, data} = Data.binary(data, 40)
    {payload, data} = Data.binary(data, 200)
    <<_::2, padding::1, extension?::1, csrc::4>> = <<flags>>

    extension =
      if extension? == 1 do
        words = div(byte_size(extension), 4)
        profile = if csrc == 0, do: 0xBEDE, else: 0x1000
        [<<profile::16, words::16>>, extension]
      else
        ""
      end

    header = <<2::2, padding::1, extension?::1, csrc::4, 1::1, type::7, seq::16, 1::32, ssrc::32>>
    {IO.iodata_to_binary([header, extension, payload]), data}
  end

  defp packet(:rtcp, data) do
    {type, data} = Data.member(data, [200, 201, 202, 203, 204, 205, 206, 207, 208])
    {count, data} = Data.integer(data, 0..31)
    {body, data} = Data.binary(data, 120)
    {delta, data} = Data.member(data, [0, 0, 0, 0, -1, 1, 1000])
    # With the SSRC of the producer, or most would be ignored.
    body = <<22_222_222::32, 22_222_222::32, body::binary>>
    length = max(div(byte_size(body), 4) + delta, 0)
    {<<2::2, 0::1, count::5, type, length::16, body::binary>>, data}
  end

  defp packet(:sctp, data) do
    {type, data} = Data.integer(data, 0..15)
    {flags, data} = Data.integer(data, 0..255)
    {body, data} = Data.binary(data, 200)
    chunk = <<type, flags, byte_size(body) + 4::16, body::binary>>
    # dcSCTP drops packets with a wrong checksum.
    head = <<5000::16, 5000::16, 0::32>>
    checksum = crc32c(<<head::binary, 0::32, chunk::binary>>)
    {<<head::binary, checksum::little-32, chunk::binary>>, data}
  end

  defp packet(:raw, data), do: Data.binary(data, 255)

  defp bytes(data, n) do
    {bytes, rest} = :erlang.split_binary(data, min(n, byte_size(data)))
    {bytes <> :binary.copy(<<0>>, n - byte_size(bytes)), rest}
  end

  defp crc32c(binary) do
    import Bitwise

    crc =
      for <<byte <- binary>>, reduce: 0xFFFFFFFF do
        crc ->
          Enum.reduce(1..8, bxor(crc, byte), fn _, c ->
            if band(c, 1) == 1, do: bxor(c >>> 1, 0x82F63B78), else: c >>> 1
          end)
      end

    bxor(crc, 0xFFFFFFFF)
  end
end
