defmodule Overlander.Locales do
  @moduledoc """
  UI languages the app supports, default first. Kept in the domain so account
  validation does not depend on the web layer; `OverlanderWeb.Gettext` is
  configured with the same list.
  """

  @all ~w(pt_BR es en)

  @doc "Supported locales, default first."
  def all, do: @all

  @doc "Default locale."
  def default, do: hd(@all)
end
