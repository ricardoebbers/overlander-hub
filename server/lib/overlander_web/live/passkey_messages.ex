defmodule OverlanderWeb.PasskeyMessages do
  @moduledoc "Plain-language messages for passkey failures."

  @doc "Message for an error reason coming from the server-side checks."
  def for_reason(:unknown_passkey), do: "Esta passkey não é deste painel."
  def for_reason(:user_not_active), do: "Seu acesso está suspenso. Fale com o dono da viagem."
  def for_reason(:not_found), do: "Convite inválido."
  def for_reason(:used), do: "Este convite já foi usado ou cancelado."
  def for_reason(:expired), do: "Este convite expirou. Peça um novo."
  def for_reason(:no_challenge), do: "Comece de novo pelo botão."
  def for_reason(%Ecto.Changeset{}), do: "Confira o nome e tente de novo."
  def for_reason(_other), do: "Não deu certo. Tente de novo."

  @doc "Message for a DOMException name raised by the browser."
  def for_browser("NotAllowedError"), do: "Cancelado ou sem resposta. Tente de novo."
  def for_browser("NotSupportedError"), do: "Este navegador não aceita passkeys."
  def for_browser("InvalidStateError"), do: "Este aparelho já tem uma passkey para este painel."
  def for_browser("SecurityError"), do: "O endereço do painel não confere. Use o link original."
  def for_browser(_name), do: "O navegador recusou a passkey. Tente de novo."
end
