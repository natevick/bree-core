defmodule Bree.Agents.Provisioner do
  @moduledoc """
  What an agent's sandbox is: its template, its egress policy and its harness
  session. Model access comes from the organization (ADR 0012). Config
  (`:bree, Bree.Agents.Provisioner`):

    * `tool_gateway_url` — the core's MCP endpoint as sandboxes reach it
    * `tool_gateway_audience` — the audience of the actor JWT the gateway injects
    * `git_gateway_url` — the git gateway as sandboxes reach it (ADR 0017)
  """

  alias Bree.Agents.{Agent, Instructions}
  alias Bree.Git.Repository
  alias Bree.Repo

  @doc """
  The agent's egress rules and runner session, or why it can't run: the model
  API with the organization's credential and the tool gateway for every agent,
  and the git gateway for task agents.
  """
  def plan(%Agent{} = agent) do
    repo = repository(agent)

    with {:ok, kind, rules} <- rules(agent, repo) do
      {:ok, rules, session(agent, kind, repo)}
    end
  end

  @doc """
  The agent's egress rules: the model API, the tool gateway, the git gateway
  for task agents, the model APIs of credentials granted to the repository's
  task agents (ADR 0030), and the hosts of secrets granted to agents (ADR 0025).
  """
  def rules(%Agent{} = agent, repo) do
    with {:ok, kind, model_rule} <- Bree.Models.access(agent.org_id, agent.harness) do
      {:ok, kind,
       [model_rule, tool_gateway_rule()] ++
         if(repo, do: [git_gateway_rule()], else: []) ++
         Bree.Models.granted_rules(agent.org_id, agent.harness, repo && repo.path) ++
         secret_rules(agent, repo)}
    end
  end

  defp secret_rules(agent, repo) do
    path = repo && repo.path

    for s <- Bree.Secrets.own_for_org(agent.org_id),
        Bree.Secrets.Grant.allows_agent?(s.grant, path) do
      egress = s.grant["egress"]

      header =
        %{
          header: egress["header"],
          credential_uri: Bree.Models.credential_uri(agent.org_id, s.name)
        }
        |> then(&if(egress["prefix"], do: Map.put(&1, :prefix, egress["prefix"]), else: &1))

      %{https: %{hostnames: egress["hosts"], effects: %{replace_headers: [header]}}}
    end
  end

  @doc "The repository a task agent's task works in."
  def repository(%Agent{kind: "task"} = agent) do
    task = Repo.get_by!(Bree.Tasks.Task, agent_id: agent.id)
    Repo.get!(Repository, task.repository_id)
  end

  def repository(_agent), do: nil

  defp task(%Agent{kind: "task"} = agent), do: Repo.get_by!(Bree.Tasks.Task, agent_id: agent.id)
  defp task(_agent), do: nil

  @doc """
  The script that checks out a task's repository into its workspace, once:
  `/workspace` becomes a clone whose origin is the git gateway. The gateway's
  placeholder header is replaced by the egress gateway with the actor's JWT.
  """
  # The snapshot may hold an older commit's files: the checkout replaces them, and files that commit has since deleted go.
  def checkout_script(%Repository{} = repo, %Bree.Tasks.Task{ref: ref, commit: commit}) do
    gateway = String.trim_trailing(config()[:git_gateway_url], "/") <> "/"
    origin = gateway <> repo.host <> "/" <> repo.path <> ".git"
    branch = String.replace_prefix(ref, "refs/heads/", "")

    """
    set -e
    cd /workspace
    if git rev-parse -q --verify HEAD >/dev/null 2>&1; then exit 0; fi
    git init -q
    git config #{sh("http.#{gateway}.extraHeader")} "Authorization: Bearer placeholder"
    git remote remove origin 2>/dev/null || true
    git remote add origin #{sh(origin)}
    git fetch -q --depth=50 origin #{sh(ref)}
    git checkout -q -f -B #{sh(branch)} #{sh(commit)}
    git clean -q -f -d
    git branch -q --set-upstream-to=origin/#{sh(branch)} 2>/dev/null || true
    """
  end

  defp sh(value), do: "'" <> String.replace(value, "'", "'\\''") <> "'"

  defp git_gateway_rule do
    uri = URI.parse(config()[:git_gateway_url])

    %{
      http: %{
        hostnames: [uri.host],
        ports: [uri.port],
        effects: %{
          replace_headers: [
            %{
              header: "Authorization",
              prefix: "Bearer ",
              actor_jwt: %{audiences: [config()[:tool_gateway_audience]], expiration_seconds: 900}
            }
          ]
        }
      }
    }
  end

  defp tool_gateway_rule do
    uri = URI.parse(config()[:tool_gateway_url])

    %{
      http: %{
        hostnames: [uri.host],
        ports: [uri.port],
        effects: %{
          replace_headers: [
            %{
              header: "Authorization",
              prefix: "Bearer ",
              actor_jwt: %{audiences: [config()[:tool_gateway_audience]], expiration_seconds: 900}
            }
          ]
        }
      }
    }
  end

  defp session(%Agent{} = agent, model_credential, repo) do
    %{
      model_credential: model_credential,
      harness: agent.harness,
      model: agent.model,
      cwd: "/workspace",
      system_prompt: Instructions.system_prompt(agent, repo, task(agent)),
      builtin_tools: agent.kind != "front",
      mcp_servers: mcp_servers(agent)
    }
  end

  # The placeholder header is replaced by the egress gateway with the actor's JWT.
  defp mcp_servers(%Agent{}) do
    [
      %{
        type: "http",
        name: "bree",
        url: config()[:tool_gateway_url],
        headers: [%{name: "Authorization", value: "Bearer placeholder"}]
      }
    ]
  end

  defp config, do: Application.fetch_env!(:bree, __MODULE__)
end
