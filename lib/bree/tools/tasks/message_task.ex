defmodule Bree.Tools.Tasks.MessageTask do
  @moduledoc false
  @behaviour Bree.Tools.Tool
  alias Bree.Tools.Tasks, as: T

  @impl true
  def name, do: "message_task"

  @impl true
  def description,
    do:
      "Task message: sends a message to a task's agent: to change or add to what it's doing, or to " <>
        "continue a finished task with its context. It reaches the agent at once and steers " <>
        "the work in progress, if any. When the agent's work ends, the outcome is reported " <>
        "to this conversation."

  @impl true
  def input_schema,
    do: %{
      "type" => "object",
      "properties" => %{"task_id" => %{"type" => "string"}, "message" => %{"type" => "string"}},
      "required" => ["task_id", "message"]
    }

  @impl true
  def catalog,
    do: %{
      section: :tasks,
      when:
        "To steer a task's work, or to continue a task, even a finished one, with its context.",
      keywords: ["steer", "continue", "follow up", "tell the task", "redirect"],
      always_load: true,
      cli: ["bree tasks say <id>"],
      api: ["POST /api/v0/tasks/:id/messages", "GET /api/v0/tasks/:id/messages/:message_id"]
    }

  @impl true
  def agents, do: [:front]

  @impl true
  def call(ctx, %{"task_id" => id, "message" => message}) do
    with {:ok, principal} <- T.principal(ctx),
         {:ok, task} <- T.fetch(ctx, id) do
      case Bree.Tasks.message(task, principal, message, "front_agent", ctx.agent.conversation_id) do
        {:ok, message} -> {:ok, %{task_id: task.id, message_id: message.id}}
        {:error, :cancelled} -> {:error, "the task was cancelled"}
        {:error, {:expired, task}} -> {:error, expired(task)}
        {:error, e} -> {:error, T.errors(e)}
      end
    end
  end

  defp expired(task) do
    repo = Bree.Repo.get!(Bree.Git.Repository, task.repository_id)
    base = if task.branch, do: ", base: #{inspect(task.branch)}", else: ""

    Bree.Tasks.expired_notice(task) <>
      " Tell the person, and offer to start one: start_task with repository: " <>
      "#{inspect(repo.path)}#{base}, and instructions that carry over what the expired " <>
      "task's latest result says, since the new task's agent starts without its context."
  end
end
