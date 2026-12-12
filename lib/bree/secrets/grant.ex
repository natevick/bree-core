defmodule Bree.Secrets.Grant do
  @moduledoc """
  What may use an organization's secret, and how (ADR 0025). A secret with no
  grant is used by nothing.

    * `egress`: hosts whose requests carry it, as a header (`header`,
      optional `prefix`) or as basic auth (`username`), `for` build steps,
      agents or both. Agents' egress gateway sends headers only.
    * `mount`: build steps may receive it as a file.
    * `images`: `registries` the builder pulls service images from with it,
      as basic auth with `username`.
    * `repositories`: the repositories whose builds and task agents may use
      it; all when empty. A front agent works in no repository, so it gets
      only secrets without this limit.
    * `refs`: which builds may use it: `trusted` (default-branch builds no
      task started) or `any`. A mounted secret goes only to trusted builds.

  A model credential's grant has `repositories` alone, never empty: the
  repositories whose task agents may use it whatever their harness (ADR 0030).
  """

  @host ~r/^(\*\.)?([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$/
  @registry ~r/^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}(:[0-9]{1,5})?$/
  @header ~r/^[A-Za-z0-9-]{1,64}$/
  @reserved_headers ~w(host content-length transfer-encoding connection upgrade te trailer proxy-authorization)

  @model_repositories "a model credential's grant names at least one repository; there is no all-repositories form"

  @type t :: map

  @doc "Validates and normalizes a grant from the API."
  @spec normalize(map | nil) :: {:ok, t | nil} | {:error, String.t()}
  def normalize(nil), do: {:ok, nil}

  def normalize(grant) when is_map(grant) do
    with :ok <- known_keys(grant, ~w(egress mount images repositories refs)),
         {:ok, egress} <- egress(grant["egress"]),
         {:ok, mount} <- boolean(grant["mount"], "mount"),
         {:ok, images} <- images(grant["images"]),
         {:ok, repos} <- strings(grant["repositories"], "repositories", &repository?/1),
         {:ok, refs} <- refs(grant["refs"]),
         :ok <- mount_refs(mount, refs) do
      {:ok,
       %{
         "egress" => egress,
         "mount" => mount,
         "images" => images,
         "repositories" => repos,
         "refs" => refs
       }
       |> Map.reject(fn {_, v} -> v in [nil, false, []] end)}
    end
  end

  def normalize(_), do: {:error, "a grant is an object"}

  def normalize_model(nil), do: {:ok, nil}

  def normalize_model(grant) when is_map(grant) do
    with true <- Map.keys(grant) -- ["repositories"] == [] || {:error, :model_grant},
         {:ok, repos} <- strings(grant["repositories"], "repositories", &repository?/1),
         true <- repos != [] || {:error, @model_repositories} do
      {:ok, %{"repositories" => repos}}
    end
  end

  def normalize_model(_), do: {:error, :model_grant}

  def model_repositories(%{"repositories" => repos}) when is_list(repos), do: repos
  def model_repositories(_), do: []

  def allows_model?(grant, repo) when is_binary(repo), do: repo in model_repositories(grant)
  def allows_model?(_grant, _repo), do: false

  @doc "Whether the grant lets a build of `repo` (its path), trusted or not, use it for `use`."
  def allows?(nil, _use, _repo, _trusted), do: false

  def allows?(grant, use, repo, trusted) do
    used?(grant, use) and repo_allowed?(grant, repo) and
      (trusted or (use != :mount and grant["refs"] == "any"))
  end

  @doc "Whether an agent working in `repo` (its path, or nil) may use the secret at egress."
  def allows_agent?(nil, _repo), do: false

  def allows_agent?(grant, repo),
    do: "agents" in (get_in(grant, ["egress", "for"]) || []) and repo_allowed?(grant, repo)

  @doc "The hosts an agents' grant names."
  def agent_hosts(%{"egress" => %{"for" => for_, "hosts" => hosts}}) do
    if "agents" in for_, do: hosts, else: []
  end

  def agent_hosts(_), do: []

  defp used?(grant, :mount), do: grant["mount"] == true
  defp used?(grant, :egress), do: "builds" in (get_in(grant, ["egress", "for"]) || [])
  defp used?(grant, :images), do: is_map(grant["images"])

  defp repo_allowed?(grant, repo) do
    case grant["repositories"] || [] do
      [] -> true
      repos -> repo in repos
    end
  end

  @doc "The header a request carries for the secret's egress grant: `{name, value}`."
  def header(%{"username" => user}, value),
    do: {"Authorization", "Basic " <> Base.encode64(user <> ":" <> value)}

  def header(%{"header" => header} = egress, value),
    do: {header, (egress["prefix"] || "") <> value}

  @doc "Why a value can't be sent in a header, or nil."
  def header_problem(value) do
    if String.valid?(value) and not String.contains?(value, ["\r", "\n", <<0>>]),
      do: nil,
      else: "a secret sent at egress must be text on one line"
  end

  defp egress(nil), do: {:ok, nil}

  defp egress(%{} = e) do
    with :ok <- known_keys(e, ~w(hosts header prefix username for)),
         {:ok, hosts} <- strings(e["hosts"], "egress.hosts", &(&1 =~ @host)),
         true <- hosts != [] || {:error, "egress.hosts names at least one host"},
         {:ok, for_} <- strings(e["for"], "egress.for", &(&1 in ["builds", "agents"])),
         true <- for_ != [] || {:error, "egress.for names builds, agents or both"} do
      case {e["header"], e["username"]} do
        {nil, user} when is_binary(user) and user != "" ->
          cond do
            e["prefix"] ->
              {:error, "egress.prefix goes with a header, not a username"}

            "agents" in for_ ->
              {:error, "agents' requests carry a header; give egress.header, not a username"}

            true ->
              {:ok, %{"hosts" => hosts, "username" => user, "for" => for_}}
          end

        {header, nil} when is_binary(header) ->
          cond do
            not (header =~ @header) ->
              {:error, "egress.header isn't a header name"}

            String.downcase(header) in @reserved_headers ->
              {:error, "egress.header can't be #{header}"}

            not (is_nil(e["prefix"]) or
                     (is_binary(e["prefix"]) and is_nil(header_problem(e["prefix"])))) ->
              {:error, "egress.prefix is text on one line"}

            true ->
              {:ok,
               Map.reject(
                 %{"hosts" => hosts, "header" => header, "prefix" => e["prefix"], "for" => for_},
                 fn {_, v} -> is_nil(v) end
               )}
          end

        _ ->
          {:error, "egress names a header or a username, not both"}
      end
    end
  end

  defp egress(_), do: {:error, "egress is an object"}

  defp images(nil), do: {:ok, nil}

  defp images(%{} = i) do
    with :ok <- known_keys(i, ~w(registries username)),
         {:ok, regs} <- strings(i["registries"], "images.registries", &(&1 =~ @registry)),
         true <- regs != [] || {:error, "images.registries names at least one registry"},
         true <-
           (is_binary(i["username"]) and i["username"] != "") ||
             {:error, "images.username is required"} do
      {:ok, %{"registries" => regs, "username" => i["username"]}}
    end
  end

  defp images(_), do: {:error, "images is an object"}

  defp strings(nil, _what, _valid), do: {:ok, []}

  defp strings(list, what, valid) when is_list(list) do
    if Enum.all?(list, &is_binary/1) and Enum.all?(list, &valid.(String.downcase(&1))),
      do: {:ok, list |> Enum.map(&String.downcase/1) |> Enum.uniq() |> Enum.sort()},
      else: {:error, "#{what} has an invalid entry"}
  end

  defp strings(_, what, _), do: {:error, "#{what} is a list"}

  defp repository?(path), do: path =~ ~r|^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$|

  defp boolean(nil, _), do: {:ok, false}
  defp boolean(b, _) when is_boolean(b), do: {:ok, b}
  defp boolean(_, what), do: {:error, "#{what} is true or false"}

  defp refs(nil), do: {:ok, "trusted"}
  defp refs(r) when r in ["trusted", "any"], do: {:ok, r}
  defp refs(_), do: {:error, "refs is trusted or any"}

  defp mount_refs(true, "any"),
    do: {:error, "a mounted secret goes only to trusted builds, so it can't have refs any"}

  defp mount_refs(_, _), do: :ok

  defp known_keys(map, keys) do
    case Map.keys(map) -- keys do
      [] -> :ok
      [k | _] -> {:error, "unknown grant field #{k}"}
    end
  end
end
