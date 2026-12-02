defmodule OverlanderWeb.TranslationsTest do
  @moduledoc """
  Every message has a real translation in pt_BR and es: no empty or fuzzy
  entries, and the same %{placeholders} as the English msgid. English uses
  the msgids themselves, so only a few format overrides live in en.
  """
  use ExUnit.Case, async: true

  @root Path.expand("../../priv/gettext", __DIR__)

  for locale <- ~w(pt_BR es),
      file <- Path.wildcard(Path.join([@root, locale, "LC_MESSAGES", "*.po"])) do
    @external_resource file
    @file_path file

    test "#{locale}/#{Path.basename(file)} is complete" do
      po = Expo.PO.parse_file!(@file_path)

      problems =
        for message <- po.messages,
            problem = problem(message),
            do: "#{inspect(Enum.join(message.msgid))}: #{problem}"

      assert problems == []
    end
  end

  test "every locale has every domain" do
    for locale <- ~w(pt_BR es en), domain <- ~w(default errors) do
      assert File.exists?(Path.join([@root, locale, "LC_MESSAGES", "#{domain}.po"])),
             "#{locale}/#{domain}"
    end
  end

  defp problem(message) do
    cond do
      Expo.Message.has_flag?(message, "fuzzy") ->
        "fuzzy"

      Enum.any?(strings(message), &(&1 == "")) ->
        "empty"

      Enum.any?(strings(message), &(placeholders(&1) != placeholders(Enum.join(message.msgid)))) ->
        "placeholders differ"

      true ->
        nil
    end
  end

  defp strings(%Expo.Message.Singular{msgstr: str}), do: [Enum.join(str)]

  defp strings(%Expo.Message.Plural{msgstr: forms}),
    do: forms |> Map.values() |> Enum.map(&Enum.join/1)

  defp placeholders(text),
    do: ~r/%\{(\w+)\}/ |> Regex.scan(text) |> Enum.map(&List.last/1) |> Enum.sort()
end
