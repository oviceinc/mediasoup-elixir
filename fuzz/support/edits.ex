defmodule Fuzz.Edits do
  @moduledoc """
  Reads a few edits from the fuzzer's bytes and applies them to a valid term.

  Random bytes would nearly always fail at the first field, so start from options that
  are accepted and break them in a few places.
  """
  alias Kabeam.Data

  @uuid "00000000-0000-4000-8000-000000000000"

  @values [nil, true, false, 0, 1, 2, -1, 255, 256, 65_535, 65_536] ++
            [2_147_483_648, 4_294_967_295, 4_294_967_296] ++
            [9_007_199_254_740_993, 18_446_744_073_709_551_615, 18_446_744_073_709_551_616] ++
            [-1.5, 1.0e308, "", "0", "\0", "é", <<255>>, [], %{}, {}, :error, :undefined] ++
            [@uuid, "127.0.0.1", "::1", "0.0.0.0", "999.1.1.1", "localhost", "udp", "tcp"] ++
            ["audio", "video", "audio/opus", "audio/PCMU", "audio/telephone-event", "audio/CN"] ++
            ["audio/multiopus", "video/VP8", "video/VP9", "video/H264", "video/H265", "video/AV1"] ++
            ["video/rtx", "audio/rtx", "video/", "S1T3", "L1T3", "L3T3", "L3T3_KEY", "S3T3h"] ++
            ["S99999999999T0", "sendrecv", "sendonly", "inactive", "apt", "packetization-mode"] ++
            ["profile-level-id", "4d0032", "42e01f", "nack", "pli", "transport-cc", "goog-remb"] ++
            [
              "urn:ietf:params:rtp-hdrext:sdes:mid",
              "urn:ietf:params:rtp-hdrext:sdes:rtp-stream-id"
            ]

  @doc "Applies up to `max` edits. Returns `{term, rest}`."
  def apply(data, term, max \\ 5) do
    {edits, data} = Data.list(data, max, &edit/1)
    {Enum.reduce(edits, term, &apply_edit/2), data}
  end

  defp edit(data) do
    {place, data} = Data.integer(data, 0..65_535)
    {op, data} = Data.member(data, [:value, :value, :integer, :string, :delete, :repeat, :swap])

    {arg, data} =
      case op do
        :value -> Data.member(data, @values)
        :integer -> Data.integer(data, 0..4_294_967_295)
        :string -> Data.string(data, 64)
        :swap -> Data.integer(data, 0..65_535)
        :repeat -> Data.member(data, [2, 3, 17, 300])
        :delete -> {nil, data}
      end

    {{op, place, arg}, data}
  end

  defp apply_edit({op, place, arg}, term) do
    case paths(term) do
      [] ->
        term

      paths ->
        path = pick(paths, place)

        case op do
          :delete -> update(term, path, fn _ -> [] end)
          :repeat -> update(term, path, &List.duplicate(&1, arg))
          :swap -> update(term, path, fn _ -> [get(term, pick(paths, arg))] end)
          _ -> update(term, path, fn _ -> [arg] end)
        end
    end
  end

  defp pick(list, index), do: Enum.at(list, rem(index, length(list)))

  defp paths(%_{} = _struct), do: []

  defp paths(map) when is_map(map) do
    for {key, value} <- Enum.sort(map), path <- [[] | paths(value)], do: [key | path]
  end

  defp paths(list) when is_list(list) do
    for {value, i} <- Enum.with_index(list), path <- [[] | paths(value)], do: [i | path]
  end

  defp paths(_), do: []

  defp get(term, []), do: term
  defp get(map, [key | path]) when is_map(map), do: get(Map.fetch!(map, key), path)
  defp get(list, [i | path]), do: get(Enum.at(list, i), path)

  # `fun` returns the values to put in place of the old one: none, one, or several.
  defp update(map, [key], fun) when is_map(map) do
    case fun.(Map.fetch!(map, key)) do
      [] ->
        Map.delete(map, key)

      [value] ->
        Map.put(map, key, value)

      # Only lists can hold several.
      [value | _] = values ->
        Map.put(map, key, if(is_list(value), do: Enum.concat(values), else: value))
    end
  end

  defp update(list, [i], fun) do
    {before, [value | rest]} = Enum.split(list, i)
    before ++ fun.(value) ++ rest
  end

  defp update(map, [key | path], fun) when is_map(map),
    do: Map.update!(map, key, &update(&1, path, fun))

  defp update(list, [i | path], fun), do: List.update_at(list, i, &update(&1, path, fun))
end
