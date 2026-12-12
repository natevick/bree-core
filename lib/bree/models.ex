defmodule Bree.Models do
  @moduledoc """
  How an organization pays for models (ADR 0012): a secret named after each
  provider, set with `bree secrets set`, whose kind says what it is. From that kind come the agent's egress rule (which
  header the gateway fills) and the runner's `model_credential` (which variable
  the harness expects, as a placeholder). An owner can also grant a credential
  to the task agents of named repositories, whatever their harness (ADR 0030).
  """
  alias Bree.{Scope, Secrets}
  alias Bree.Secrets.Grant

  @providers %{
    "anthropic" => %{host: "api.anthropic.com", harness: "claude-code"},
    "openai" => %{host: "api.openai.com", harness: "codex"}
  }

  @kinds %{
    "anthropic_api_key" => %{header: "x-api-key", prefix: nil},
    "anthropic_oauth_token" => %{header: "Authorization", prefix: "Bearer "},
    "openai_api_key" => %{header: "Authorization", prefix: "Bearer "}
  }

  def providers, do: Map.keys(@providers)

  @doc "The model providers' API hosts, whose credentials only model secrets carry."
  def hosts, do: Enum.map(@providers, fn {_, p} -> p.host end)

  @doc "The provider whose credential agents of `harness` use."
  def provider_for(harness),
    do: Enum.find_value(@providers, fn {name, p} -> if p.harness == harness, do: name end)

  @doc "The harness whose agents use the provider's credential."
  def harness(provider), do: get_in(@providers, [provider, :harness])

  @doc "Sets the organization's credential for `provider`, through `Bree.Secrets.set/5`. The kind is read from the credential's shape."
  def set(%Scope{principal: %{role: "owner"}} = scope, provider, credential) do
    credential = String.trim(credential || "")

    with {:ok, _} <- provider(provider),
         {:ok, kind} <- kind(provider, credential) do
      Secrets.put(scope, provider, kind, credential)
    end
  end

  def set(_scope, _provider, _credential), do: {:error, :not_an_owner}

  @doc "The organization's model credentials: provider, kind, and when and by whom they were set."
  def list(%Scope{} = scope),
    do: scope |> Secrets.list() |> Enum.filter(&Map.has_key?(@providers, &1.name))

  defp provider(p),
    do: if(Map.has_key?(@providers, p), do: {:ok, p}, else: {:error, :unknown_provider})

  defp kind("anthropic", "sk-ant-oat" <> _), do: {:ok, "anthropic_oauth_token"}
  defp kind("anthropic", "sk-ant-" <> _), do: {:ok, "anthropic_api_key"}
  defp kind("openai", "sk-" <> _), do: {:ok, "openai_api_key"}
  defp kind(_, _), do: {:error, :unrecognized_credential}

  @doc """
  What a harness needs from the organization: `{:ok, kind, egress_rule}`, or an
  error that says how to fix it.
  """
  def access(org_id, harness) do
    provider = provider_for(harness)

    case Secrets.get(org_id, provider) do
      nil ->
        {:error,
         %Bree.Agents.SetupError{
           code: "no_model_access",
           message:
             "the organization has no #{provider} credential; an owner can add one with: bree secrets set #{provider}"
         }}

      %{kind: kind} ->
        {:ok, kind, rule(org_id, provider, kind)}
    end
  end

  def granted_rules(org_id, harness, repo) do
    for {provider, _} <- @providers,
        provider != provider_for(harness),
        %{kind: kind, grant: grant} <- [Secrets.get(org_id, provider)],
        Grant.allows_model?(grant, repo),
        do: rule(org_id, provider, kind)
  end

  defp rule(org_id, provider, kind) do
    %{host: host} = Map.fetch!(@providers, provider)
    %{header: header, prefix: prefix} = Map.fetch!(@kinds, kind)

    %{
      https: %{
        hostnames: [host],
        effects: %{
          replace_headers: [
            %{header: header, prefix: prefix, credential_uri: credential_uri(org_id, provider)}
          ]
        }
      }
    }
  end

  @doc "The URI bree-egress resolves for the organization's secret `name`."
  def credential_uri(org_id, name), do: "ate-secret://bree.bot/#{org_id}/#{name}"
end
