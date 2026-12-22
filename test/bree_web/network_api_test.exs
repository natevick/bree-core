defmodule BreeWeb.NetworkApiTest do
  use BreeWeb.ConnCase, async: false

  import Mox
  alias Bree.{Fixtures, Network, Repo}

  setup :set_mox_global

  setup %{conn: conn} do
    Ecto.Adapters.SQL.Sandbox.mode(Bree.Repo.Postgres, {:shared, self()})
    stub(Bree.SubstrateMock, :put_egress_policy, fn _, _, _ -> {:ok, %{}} end)

    {:ok, org} = Fixtures.create_organization(%{name: "Acme", slug: "acme", atespace: "acme"})
    {ada, owner} = Fixtures.member!(org, "ada", "owner")
    {bob, member} = Fixtures.member!(org, "bob")
    repo = Fixtures.github!(org, owner)
    Fixtures.link_github!(bob, "bob")
    Fixtures.stub_github(["bob"])

    task =
      Repo.with_org(org.id, fn ->
        Network.put_defaults(org.id)

        {:ok, _} =
          Bree.Secrets.put(
            Bree.Scope.new(org, owner),
            "anthropic",
            "anthropic_oauth_token",
            "sk-ant-oat-test"
          )

        conv =
          Repo.insert!(%Bree.Conversations.Conversation{org_id: org.id, created_by_id: member.id})

        agent =
          Repo.insert!(%Bree.Agents.Agent{
            org_id: org.id,
            conversation_id: conv.id,
            kind: "task",
            harness: "claude-code",
            sandbox_name: "task-1",
            status: "ready"
          })

        Repo.insert!(%Bree.Tasks.Task{
          org_id: org.id,
          conversation_id: conv.id,
          agent_id: agent.id,
          requested_by_id: member.id,
          repository_id: repo.id,
          ref: "refs/heads/main",
          commit: String.duplicate("c", 40),
          title: "t",
          intent: "i",
          status: "working"
        })
      end)

    %{
      conn: conn,
      org: org,
      task: task,
      owner: {Fixtures.token!(ada), "acme"},
      owner_read: {Fixtures.token!(ada, ~w(read write)), "acme"},
      member: {Fixtures.token!(bob), "acme"}
    }
  end

  defp api(conn, {token, org}),
    do:
      conn
      |> put_req_header("authorization", "Bearer " <> token)
      |> put_req_header("bree-org", org)

  test "members read the policy; owners with the setup scope change it", %{conn: conn} = ctx do
    n = conn |> api(ctx.member) |> get("/api/v0/network") |> json_response(200)

    assert [%{"preset" => "package-registries", "kinds" => ["task", "run"], "hosts" => hosts}] =
             n["network"]["rules"]

    assert "pypi.org" in hosts

    assert n["network"]["settings"] == %{
             "ceiling" => [],
             "member_ceiling" => [],
             "requests" => %{"enabled" => false, "kinds" => ["task"], "repositories" => []}
           }

    assert [%{"name" => "package-registries", "mode" => "passthrough"}] = n["network"]["presets"]

    assert %{"error" => "forbidden"} =
             conn
             |> api(ctx.member)
             |> patch("/api/v0/network", %{ceiling: ["a.example.com"]})
             |> json_response(403)

    assert %{"error" => "insufficient_scope"} =
             conn
             |> api(ctx.owner_read)
             |> patch("/api/v0/network", %{ceiling: ["a.example.com"]})
             |> json_response(403)

    assert %{"message" => "ceiling * lets every host through" <> _} =
             conn
             |> api(ctx.owner)
             |> patch("/api/v0/network", %{ceiling: ["*"]})
             |> json_response(422)

    n =
      conn
      |> api(ctx.owner)
      |> patch("/api/v0/network", %{
        ceiling: ["*.example.com"],
        requests: %{enabled: true, kinds: ["task", "run"]}
      })
      |> json_response(200)

    assert n["network"]["settings"]["ceiling"] == ["*.example.com"]
    assert n["network"]["settings"]["requests"]["kinds"] == ["run", "task"]

    r =
      conn
      |> api(ctx.owner)
      |> post("/api/v0/network/rules", %{
        hosts: ["api.example.com"],
        ports: [443, 8443],
        kinds: ["front"]
      })
      |> json_response(201)

    assert %{"mode" => "inspect", "ports" => [443, 8443], "kinds" => ["front"], "open" => false} =
             r["rule"]

    assert %{"message" => "* opens every host" <> _} =
             conn
             |> api(ctx.owner)
             |> post("/api/v0/network/rules", %{hosts: ["*"]})
             |> json_response(422)

    assert %{"result" => "removed"} =
             conn
             |> api(ctx.owner)
             |> delete("/api/v0/network/rules/#{r["rule"]["id"]}")
             |> json_response(200)

    assert conn
           |> api(ctx.owner)
           |> delete("/api/v0/network/rules/#{r["rule"]["id"]}")
           |> json_response(404)
  end

  test "a task's effective policy says why each rule applies", %{conn: conn} = ctx do
    body =
      conn |> api(ctx.member) |> get("/api/v0/tasks/#{ctx.task.id}/network") |> json_response(200)

    whys = Enum.map(body["network"]["rules"], & &1["source"]["why"])
    assert "Bree's own: the model API" in whys
    assert "Bree's own: the git gateway" in whys
    assert "the organization's baseline: preset package-registries" in whys
    assert body["network"]["requests_enabled"] == false
  end

  test "a message to a task says whether it reached the agent", %{conn: conn} = ctx do
    %{id: id} =
      Repo.with_org(ctx.org.id, fn ->
        Repo.insert!(%Bree.Conversations.Message{
          org_id: ctx.org.id,
          agent_id: ctx.task.agent_id,
          principal_id: ctx.task.requested_by_id,
          source: "human",
          body: "hello",
          status: "cancelled"
        })
      end)

    path = "/api/v0/tasks/#{ctx.task.id}/messages/"

    assert %{"message" => %{"id" => ^id, "status" => "cancelled"}} =
             conn |> api(ctx.member) |> get(path <> id) |> json_response(200)

    assert conn
           |> api(ctx.member)
           |> get(path <> Ecto.UUID.generate())
           |> json_response(404)
  end

  test "requests are listed and decided over the API", %{conn: conn} = ctx do
    {:ok, _} =
      Network.put_settings(Bree.Scope.new(ctx.org, owner(ctx)), %{
        "requests" => %{"enabled" => true}
      })

    agent = Repo.with_org(ctx.org.id, fn -> Bree.Tasks.agent!(ctx.task) end)

    member =
      Repo.with_org(ctx.org.id, fn ->
        Repo.get!(Bree.Accounts.Principal, ctx.task.requested_by_id)
      end)

    stub(Bree.SubstrateMock, :create_actor, fn _, name, _ -> {:ok, %{name: name}} end)
    stub(Bree.SubstrateMock, :suspend_actor, fn _, _, _ -> {:ok, %{}} end)
    {:ok, runner} = Agent.start(fn -> %{} end, name: Bree.FakeRunner)
    previous = Application.get_env(:bree, Bree.Runner)
    Application.put_env(:bree, Bree.Runner, impl: Bree.FakeRunner)

    on_exit(fn ->
      for {_, pid, _, _} <- DynamicSupervisor.which_children(Bree.Agents.ServerSupervisor),
          do: DynamicSupervisor.terminate_child(Bree.Agents.ServerSupervisor, pid)

      Agent.stop(runner)
      Application.put_env(:bree, Bree.Runner, previous)
    end)

    {:ok, _} =
      Repo.with_org(ctx.org.id, fn ->
        Bree.Network.Requests.create(
          %Bree.Tools.Context{agent: agent, org: ctx.org, principal: member, repository: nil},
          %{"hosts" => ["api.example.com"], "reason" => "needed"}
        )
      end)

    assert [%{"id" => id, "status" => "pending", "for" => "Bob", "member_may_approve" => false}] =
             conn
             |> api(ctx.member)
             |> get("/api/v0/network/requests")
             |> json_response(200)
             |> Map.fetch!("requests")

    assert %{"message" => "api.example.com is beyond what members may approve; an owner decides"} =
             conn
             |> api(ctx.member)
             |> post("/api/v0/network/requests/#{id}/approve")
             |> json_response(403)

    assert %{"request" => %{"status" => "approved", "scope" => "task", "decided_by" => "Ada"}} =
             conn
             |> api(ctx.owner)
             |> post("/api/v0/network/requests/#{id}/approve", %{scope: "task"})
             |> json_response(200)

    assert %{"error" => "not_pending"} =
             conn
             |> api(ctx.owner)
             |> post("/api/v0/network/requests/#{id}/decline")
             |> json_response(409)
  end

  test "validation adds the ceiling's refusals to the builder's problems", %{conn: conn} = ctx do
    stub(Bree.BuilderMock, :validate, fn _ ->
      {:ok,
       %{
         "environments" => [
           %{
             "name" => "web",
             "problems" => [],
             "network" => %{"allow" => [%{"hosts" => ["api.stripe.com"]}]}
           }
         ]
       }}
    end)

    body =
      conn
      |> api(ctx.member)
      |> post("/api/v0/environments/validate", %{environments: %{"web" => "version: 1"}})
      |> json_response(200)

    assert [%{"problems" => [%{"path" => "network.allow[0].hosts[0]", "message" => m}]}] =
             body["environments"]

    assert m =~ "bree network ceiling add api.stripe.com"
  end

  defp owner(ctx),
    do:
      Repo.with_org(ctx.org.id, fn ->
        Repo.get_by!(Bree.Accounts.Principal, org_id: ctx.org.id, role: "owner")
      end)
end
