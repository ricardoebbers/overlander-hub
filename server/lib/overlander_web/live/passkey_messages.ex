defmodule OverlanderWeb.PasskeyMessages do
  @moduledoc "Plain-language messages for passkey failures."

  use Gettext, backend: OverlanderWeb.Gettext

  @doc "Message for an error reason coming from the server-side checks."
  def for_reason(:unknown_passkey), do: gettext("This passkey does not belong to this dashboard.")

  def for_reason(:user_not_active),
    do: gettext("Your access is suspended. Talk to the trip owner.")

  def for_reason(:not_found), do: gettext("Invalid invite.")
  def for_reason(:used), do: gettext("This invite was already used or cancelled.")
  def for_reason(:expired), do: gettext("This invite expired. Ask for a new one.")
  def for_reason(:no_challenge), do: gettext("Start again with the button.")
  def for_reason(%Ecto.Changeset{}), do: gettext("Check the name and try again.")
  def for_reason(_other), do: gettext("That did not work. Try again.")

  @doc "Message for a DOMException name raised by the browser."
  def for_browser("NotAllowedError"), do: gettext("Cancelled or no answer. Try again.")
  def for_browser("NotSupportedError"), do: gettext("This browser does not support passkeys.")

  def for_browser("InvalidStateError"),
    do: gettext("This device already has a passkey for this dashboard.")

  def for_browser("SecurityError"),
    do: gettext("The dashboard address does not match. Use the original link.")

  def for_browser(_name), do: gettext("The browser refused the passkey. Try again.")
end
