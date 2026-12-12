defmodule BreeWeb.Api.SecretController do
  @moduledoc """
  The organization's secrets and what may use them (ADR 0025), model
  credentials included: `anthropic` and `openai` are those providers', and
  their grant only names repositories whose task agents may use them (ADR 0030). Values
  go in; they never come back out.
  """
  use BreeWeb, :controller

  import BreeWeb.Api.Auth
  alias Bree.Secrets
  alias BreeWeb.Api.Errors

  plug :require_scope, "setup" when action in [:put, :delete]

  def action(conn, opts),
    do: Bree.Repo.with_org(conn.assigns.scope.org.id, fn -> super(conn, opts) end)

  def index(conn, _params),
    do: json(conn, %{secrets: Enum.map(Secrets.own(conn.assigns.scope), &secret/1)})

  def show(conn, %{"name" => name}) do
    case Secrets.own(conn.assigns.scope, name) do
      {:ok, s} -> json(conn, %{secret: secret(s)})
      {:error, reason} -> error(conn, reason, name)
    end
  end

  def put(conn, %{"name" => name} = params) do
    with {:ok, value} <- value(params),
         {:ok, s} <-
           Secrets.set(conn.assigns.scope, name, value, params["grant"],
             grant: Map.has_key?(params, "grant")
           ) do
      json(conn, %{secret: secret(s), result: if(value, do: "set", else: "granted")})
    else
      {:error, reason} -> error(conn, reason, name)
    end
  end

  def delete(conn, %{"name" => name}) do
    case Secrets.remove(conn.assigns.scope, name) do
      {:ok, s} -> json(conn, %{secret: secret(s), result: "deleted"})
      {:error, reason} -> error(conn, reason, name)
    end
  end

  defp value(%{"value_base64" => v}) when is_binary(v) do
    case Base.decode64(v) do
      {:ok, ""} -> {:error, :empty}
      {:ok, value} -> {:ok, value}
      :error -> {:error, {:invalid, "value_base64 isn't base64"}}
    end
  end

  defp value(%{"value" => ""}), do: {:error, :empty}
  defp value(%{"value" => v}) when is_binary(v), do: {:ok, v}
  defp value(_), do: {:ok, nil}

  defp secret(s),
    do: %{
      name: s.name,
      kind: s.kind,
      version: s.version,
      grant: s.grant,
      model: if(Secrets.model?(s), do: %{harness: Bree.Models.harness(s.name)}),
      set_by: s.set_by_id,
      updated_at: s.updated_at
    }

  defp error(conn, :not_an_owner, _),
    do:
      Errors.send_error(
        conn,
        403,
        "forbidden",
        "only an owner of this organization can manage secrets"
      )

  defp error(conn, :not_found, name),
    do: Errors.send_error(conn, 404, "not_found", "no secret #{name}")

  defp error(conn, :no_value, name),
    do: Errors.send_error(conn, 422, "invalid", "#{name} is a new secret, so it needs a value")

  defp error(conn, :empty, _), do: Errors.send_error(conn, 422, "invalid", "the value is empty")

  defp error(conn, :invalid_name, _),
    do:
      Errors.send_error(
        conn,
        422,
        "invalid",
        "a secret's name is lowercase letters, digits, dots, dashes and underscores, up to 63"
      )

  defp error(conn, :reserved, name),
    do: Errors.send_error(conn, 422, "invalid", "#{name} is a model credential's name")

  defp error(conn, :model_grant, name),
    do:
      Errors.send_error(
        conn,
        422,
        "invalid",
        "#{name} is a model credential: its host and header are fixed, and its grant only names repositories"
      )

  defp error(conn, :unrecognized_credential, name),
    do:
      Errors.send_error(conn, 422, "invalid", "that doesn't look like a #{name} API key or token")

  defp error(conn, {:unknown_repository, path}, _),
    do: Errors.send_error(conn, 422, "invalid", "the grant names #{path}, which isn't connected")

  defp error(conn, {:invalid_grant, message}, _),
    do: Errors.send_error(conn, 422, "invalid", message)

  defp error(conn, {:invalid, message}, _), do: Errors.send_error(conn, 422, "invalid", message)
end
