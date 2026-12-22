defmodule BreeWeb.Api.TaskController do
  @moduledoc """
  Tasks for people and their own agents (ADR 0020): starting one directly,
  listing those they can see, following one, and steering, stopping or
  cancelling it.
  """
  use BreeWeb, :controller

  alias Bree.{Agents, Tasks}
  alias BreeWeb.Api.{EventStream, JSON}

  import BreeWeb.Api.Auth
  plug :require_scope, "write" when action in [:create, :message, :stop, :cancel]

  def action(conn, opts),
    do: Bree.Repo.with_org(conn.assigns.scope.org.id, fn -> super(conn, opts) end)

  def index(conn, params) do
    %{org: org, principal: principal} = conn.assigns.scope

    case Tasks.filters(org.id, params) do
      {:ok, filters} ->
        tasks = Tasks.visible(org.id, principal, nil, filters)
        json(conn, %{tasks: Enum.map(tasks, &Tasks.summary(&1, nil))})

      {:error, message} ->
        conn |> put_status(422) |> json(%{error: "invalid", message: message})
    end
  end

  def create(conn, params) do
    attrs = %{
      title: params["title"],
      intent: params["instructions"],
      repository: params["repository"],
      base: params["base"],
      pull_request: params["pull_request"],
      environment: params["environment"],
      new: params["new"] == true
    }

    case Tasks.start(conn.assigns.scope.principal, attrs) do
      {:ok, task} ->
        message = Tasks.first_message(task)
        conn |> put_status(201) |> json(task |> JSON.render() |> Map.put(:message_id, message.id))

      {:error, {:existing, tasks}} ->
        conn
        |> put_status(409)
        |> json(%{
          error: "existing",
          message:
            "tasks already work on this branch: message one to continue it, or start again with new: true",
          existing: Enum.map(tasks, &Tasks.summary(&1, nil))
        })

      {:error, %Ecto.Changeset{} = cs} ->
        conn |> put_status(422) |> json(%{errors: JSON.errors(cs)})

      {:error, message} ->
        conn |> put_status(422) |> json(%{error: "invalid", message: message})
    end
  end

  def show(conn, %{"id" => id}) do
    with {:ok, task} <- fetch(conn, id), do: json(conn, Tasks.status(task))
  end

  @doc "What the task's workspace was built from, and what its branch defines now (ADR 0022)."
  def environment(conn, %{"id" => id}) do
    with {:ok, task} <- fetch(conn, id), do: json(conn, Tasks.environment(task, branch: true))
  end

  @doc "What the task's sandbox may reach on the network, and why (ADR 0033)."
  def network(conn, %{"id" => id}) do
    with {:ok, task} <- fetch(conn, id) do
      case Bree.Network.effective(Tasks.agent!(task)) do
        {:ok, view} ->
          json(conn, %{task_id: task.id, network: view})

        {:error, message} ->
          conn |> put_status(409) |> json(%{error: "unavailable", message: message})
      end
    end
  end

  def message(conn, %{"id" => id} = params) do
    with {:ok, task} <- fetch(conn, id) do
      case Tasks.message(task, conn.assigns.scope.principal, params["body"] || "", "human") do
        {:ok, m} ->
          conn |> put_status(202) |> json(%{message: JSON.render(m)})

        {:error, :cancelled} ->
          conn |> put_status(409) |> json(%{error: "cancelled"})

        {:error, {:expired, task}} ->
          conn
          |> put_status(409)
          |> json(%{
            error: "expired",
            message: Tasks.expired_notice(task),
            task: Tasks.summary(task, nil)
          })

        {:error, cs} ->
          conn |> put_status(422) |> json(%{errors: JSON.errors(cs)})
      end
    end
  end

  def show_message(conn, %{"id" => id, "message_id" => message_id}) do
    with {:ok, task} <- fetch(conn, id) do
      case Agents.get_message(task.agent_id, message_id) do
        nil -> conn |> put_status(404) |> json(%{error: "not_found"})
        m -> json(conn, %{message: JSON.render(m)})
      end
    end
  end

  def stop(conn, %{"id" => id}) do
    with {:ok, task} <- fetch(conn, id) do
      case Tasks.stop(task, conn.assigns.scope.principal) do
        {:ok, task} ->
          json(conn, JSON.render(task))

        {:error, message} ->
          conn |> put_status(502) |> json(%{error: "unreachable", message: message})
      end
    end
  end

  def cancel(conn, %{"id" => id}) do
    with {:ok, task} <- fetch(conn, id),
         {:ok, task} <- Tasks.cancel(task, conn.assigns.scope.principal) do
      json(conn, JSON.render(task))
    end
  end

  def events(conn, %{"id" => id}) do
    with {:ok, task} <- fetch(conn, id), do: EventStream.stream(conn, task.agent_id)
  end

  defp fetch(conn, id) do
    %{org: org, principal: principal} = conn.assigns.scope

    with {:ok, task} <- Tasks.get(org.id, id),
         true <- Tasks.visible?(task, principal) do
      {:ok, task}
    else
      _ -> conn |> put_status(404) |> json(%{error: "not_found"})
    end
  end
end
