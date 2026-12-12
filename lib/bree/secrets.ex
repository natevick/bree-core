defmodule Bree.Secrets do
  @moduledoc """
  An organization's secrets (ADR 0012), sealed with its own data key, which the
  install keyring wraps. Values go in and never come back out through the API:
  `reveal/2` is for the credential endpoint that bree-egress calls, and nothing else.
  """
  import Ecto.Query
  alias Bree.{Audit, Repo, Scope}
  alias Bree.Secrets.{Cipher, Grant, Keyring, OrgKey, Secret}

  @name ~r/^[a-z0-9][a-z0-9._-]{0,62}$/

  # A secret the organization sets for builds (ADR 0025), as opposed to a model credential.
  @kind "secret"

  @doc "Sets the secret `name` to `value`, replacing any earlier value and counting a new version."
  def put(%Scope{org: org, principal: principal}, name, kind, value)
      when is_binary(value) and value != "" do
    if name =~ @name do
      key = data_key!(org.id)
      sealed = Cipher.seal(key, value, aad(org.id, name))
      now = DateTime.utc_now()

      {1, [secret]} =
        Repo.insert_all(
          Secret,
          [
            %{
              id: UUIDv7.generate(),
              org_id: org.id,
              name: name,
              kind: kind,
              ciphertext: sealed,
              set_by_id: principal.id,
              version: 1,
              inserted_at: now,
              updated_at: now
            }
          ],
          on_conflict:
            from(s in Secret,
              update: [
                set: [
                  kind: ^kind,
                  ciphertext: ^sealed,
                  set_by_id: ^principal.id,
                  updated_at: ^now
                ],
                inc: [version: 1]
              ]
            ),
          conflict_target: [:org_id, :name],
          returning: true
        )

      Audit.record!(org.id, "secret.set",
        principal_id: principal.id,
        subject: secret,
        data: %{name: name, kind: kind, version: secret.version}
      )

      {:ok, secret}
    else
      {:error, :invalid_name}
    end
  end

  def put(_scope, _name, _kind, _value), do: {:error, :empty}

  @doc """
  Sets one of the organization's secrets, for an owner: its value, its grant,
  or both (ADR 0025). A new secret needs a value. A model provider's name
  (`anthropic`, `openai`) is that provider's credential: its kind comes from
  its shape, and its host and header are fixed. Its agents use it, and its grant
  can only add the task agents of named repositories (ADR 0030).
  """
  def set(scope, name, value, grant, opts \\ [])

  def set(%Scope{principal: %{role: "owner"}} = scope, name, value, grant, opts) do
    if name in Bree.Models.providers(),
      do: set_model(scope, name, value, grant, opts),
      else: set_own(scope, name, value, grant, opts)
  end

  def set(_scope, _name, _value, _grant, _opts), do: {:error, :not_an_owner}

  defp set_model(%Scope{org: org, principal: principal} = scope, name, value, grant, opts) do
    with {:ok, grant} <- model_grant(opts[:grant], grant),
         :ok <- grant_repositories(org.id, grant),
         {:ok, {saved, before}} <-
           Repo.transact(fn ->
             existing = get(org.id, name)

             with {:ok, secret} <- model_value(scope, name, value, existing, grant),
                  {:ok, saved} <- put_grant(secret, grant, principal) do
               {:ok, {saved, existing && existing.grant}}
             end
           end) do
      if Grant.model_repositories(before) != [] or Grant.model_repositories(saved.grant) != [],
        do: refresh_agents(org.id)

      {:ok, saved}
    end
  end

  defp model_grant(true, grant) do
    case Grant.normalize_model(grant) do
      {:ok, g} -> {:ok, g}
      {:error, :model_grant} -> {:error, :model_grant}
      {:error, message} -> {:error, {:invalid_grant, message}}
    end
  end

  defp model_grant(_, _), do: {:ok, :keep}

  defp model_value(scope, name, value, _existing, _grant) when is_binary(value),
    do: Bree.Models.set(scope, name, value)

  defp model_value(_scope, _name, nil, %Secret{} = existing, grant) when grant != :keep,
    do: {:ok, existing}

  defp model_value(_scope, _name, _value, _existing, _grant), do: {:error, :no_value}

  defp set_own(%Scope{org: org, principal: principal} = scope, name, value, grant, opts) do
    with :ok <- own_name(org.id, name),
         {:ok, grant} <- grant(opts[:grant], grant),
         :ok <- grant_repositories(org.id, grant),
         :ok <- agent_hosts_free(org.id, name, grant) do
      result =
        Repo.transact(fn ->
          existing = get(org.id, name)

          result =
            cond do
              is_binary(value) -> put(scope, name, @kind, value)
              existing -> {:ok, existing}
              true -> {:error, :no_value}
            end

          with {:ok, secret} <- result,
               :ok <- egress_value(secret, value, grant),
               {:ok, saved} <- put_grant(secret, grant, principal) do
            {:ok, {saved, existing && existing.grant}}
          end
        end)

      with {:ok, {saved, before}} <- result do
        if Grant.agent_hosts(before) != [] or Grant.agent_hosts(saved.grant) != [],
          do: refresh_agents(org.id)

        retry_builds(org.id)
        {:ok, saved}
      end
    end
  end

  @doc "Deletes one of the organization's secrets, for an owner."
  def remove(%Scope{org: org, principal: %{role: "owner"}} = scope, name) do
    case get(org.id, name) do
      %Secret{} = secret ->
        with {:ok, deleted} <- delete(scope, name) do
          if reaches_agents?(secret), do: refresh_agents(org.id)
          {:ok, deleted}
        end

      nil ->
        {:error, :not_found}
    end
  end

  def remove(_scope, _name), do: {:error, :not_an_owner}

  @doc "The organization's secrets, model credentials included, without their values."
  def own(%Scope{} = scope), do: list(scope)

  @doc "One of the organization's secrets, without its value."
  def own(%Scope{org: org}, name) do
    case get(org.id, name) do
      %Secret{} = s -> {:ok, s}
      nil -> {:error, :not_found}
    end
  end

  @doc "The organization's own secrets (not model credentials), for the system: no scope, with their grants."
  def own_for_org(org_id),
    do:
      Repo.all(from s in Secret, where: s.org_id == ^org_id and s.kind == @kind, order_by: s.name)

  @doc "Whether the secret is a model credential."
  def model?(%Secret{kind: kind}), do: kind != @kind

  # Agents' egress rules need hosts no other rule names.
  defp agent_hosts_free(_org_id, _name, grant) when grant in [:keep, nil], do: :ok

  defp agent_hosts_free(org_id, name, grant) do
    hosts = Grant.agent_hosts(grant)
    taken = Bree.Models.hosts()

    others =
      for s <- own_for_org(org_id),
          s.name != name,
          h <- Grant.agent_hosts(s.grant),
          do: {h, s.name}

    clash = Enum.find(others, fn {h, _} -> h in hosts end)

    cond do
      host = Enum.find(hosts, &(&1 in taken)) ->
        {:error,
         {:invalid_grant,
          "#{host} is a model provider's host; set its credential as the secret named after the provider"}}

      clash ->
        {host, other} = clash
        {:error, {:invalid_grant, "#{other} already gives agents a credential for #{host}"}}

      true ->
        :ok
    end
  end

  defp reaches_agents?(%Secret{grant: grant} = secret),
    do:
      Grant.agent_hosts(grant) != [] or (model?(secret) and Grant.model_repositories(grant) != [])

  defp retry_builds(org_id) do
    if Application.get_env(:bree, :retry_builds_on_secrets, true),
      do: Task.Supervisor.start_child(Bree.Background, fn -> Bree.Builds.retry_failed(org_id) end)
  end

  # Running agents get the new rules; their gateway resolves values at each request.
  defp refresh_agents(org_id), do: Bree.Agents.refresh_egress(org_id)

  defp own_name(org_id, name) do
    cond do
      not is_binary(name) or not (name =~ @name) -> {:error, :invalid_name}
      match?(%Secret{kind: k} when k != @kind, get(org_id, name)) -> {:error, :reserved}
      true -> :ok
    end
  end

  defp grant(true, grant) do
    case Grant.normalize(grant) do
      {:ok, g} -> {:ok, g}
      {:error, message} -> {:error, {:invalid_grant, message}}
    end
  end

  defp grant(_, _), do: {:ok, :keep}

  defp grant_repositories(_org_id, :keep), do: :ok
  defp grant_repositories(_org_id, nil), do: :ok

  defp grant_repositories(org_id, grant) do
    case Enum.reject(
           grant["repositories"] || [],
           &match?({:ok, _}, Bree.Git.get_repository(org_id, &1))
         ) do
      [] -> :ok
      [path | _] -> {:error, {:unknown_repository, path}}
    end
  end

  # A value sent in a header has to be one line of text.
  defp egress_value(secret, value, grant) do
    grant = if grant == :keep, do: secret.grant, else: grant

    with %{"egress" => _} <- grant || %{},
         value when is_binary(value) <- value || reveal_value(secret),
         problem when is_binary(problem) <- Grant.header_problem(value) do
      {:error, {:invalid_grant, problem}}
    else
      _ -> :ok
    end
  end

  defp reveal_value(secret) do
    case reveal(secret.org_id, secret.name) do
      {:ok, value, _} -> value
      _ -> nil
    end
  end

  defp put_grant(secret, :keep, _principal), do: {:ok, secret}

  defp put_grant(secret, grant, principal) do
    secret = secret |> Ecto.Changeset.change(grant: grant) |> Repo.update!()

    Audit.record!(secret.org_id, "secret.granted",
      principal_id: principal.id,
      subject: secret,
      data: %{name: secret.name, grant: grant}
    )

    {:ok, secret}
  end

  def delete(%Scope{org: org, principal: principal}, name) do
    case Repo.get_by(Secret, org_id: org.id, name: name) do
      nil ->
        {:error, :not_found}

      secret ->
        Repo.delete!(secret)

        Audit.record!(org.id, "secret.deleted",
          principal_id: principal.id,
          subject: secret,
          data: %{name: name}
        )

        {:ok, secret}
    end
  end

  @doc "The secret's metadata, without its value."
  def get(org_id, name), do: Repo.get_by(Secret, org_id: org_id, name: name)

  def list(%Scope{org: org}),
    do: Repo.all(from s in Secret, where: s.org_id == ^org.id, order_by: s.name)

  @doc "The secret's value. Only for injecting it at egress."
  def reveal(org_id, name) do
    with %Secret{} = secret <- get(org_id, name),
         %OrgKey{} = org_key <- Repo.get(OrgKey, org_id),
         {:ok, key} <- unwrap(org_key, org_id),
         {:ok, value} <- Cipher.open(key, secret.ciphertext, aad(org_id, name)) do
      {:ok, value, secret}
    else
      nil -> {:error, :not_found}
      :error -> {:error, :undecryptable}
    end
  end

  defp data_key!(org_id) do
    case Repo.get(OrgKey, org_id) do
      nil ->
        key = :crypto.strong_rand_bytes(32)
        keyring = Keyring.impl()

        Repo.insert!(
          %OrgKey{
            org_id: org_id,
            keyring: keyring.id(),
            wrapped_key: keyring.wrap(key, key_aad(org_id))
          },
          on_conflict: :nothing
        )

        # A concurrent first secret may have won the insert; use whichever key is stored.
        {:ok, key} = unwrap(Repo.get!(OrgKey, org_id), org_id)
        key

      org_key ->
        {:ok, key} = unwrap(org_key, org_id)
        key
    end
  end

  defp unwrap(%OrgKey{keyring: id, wrapped_key: wrapped}, org_id) do
    keyring = Keyring.impl()

    if keyring.id() == id,
      do: keyring.unwrap(wrapped, key_aad(org_id)),
      else:
        raise(
          "organization #{org_id}'s key is wrapped by keyring #{id}, but the install uses #{keyring.id()}"
        )
  end

  defp key_aad(org_id), do: "bree.org_key:" <> org_id
  defp aad(org_id, name), do: "bree.secret:" <> org_id <> ":" <> name
end
