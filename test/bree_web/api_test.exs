defmodule BreeWeb.ApiTest do
  use BreeWeb.ConnCase, async: false

  import Mox
  alias Bree.{Fixtures}

  setup :set_mox_global

  setup %{conn: conn} do
    Ecto.Adapters.SQL.Sandbox.mode(Bree.Repo.Postgres, {:shared, self()})
    stub(Bree.SubstrateMock, :create_actor, fn _, name, _ -> {:ok, %{name: name}} end)
    stub(Bree.SubstrateMock, :put_egress_policy, fn _, _, _ -> {:ok, %{}} end)
    stub(Bree.SubstrateMock, :suspend_actor, fn _, _, _ -> {:ok, %{}} end)
    stub(Bree.RunnerMock, :put_session, fn _, _ -> {:ok, %{}} end)

    {:ok, org} =
      Bree.Fixtures.create_organization(%{name: "Acme", slug: "acme", atespace: "acme"})

    {ada, _} = Fixtures.member!(org, "ada", "owner")

    {:ok, other} =
      Bree.Fixtures.create_organization(%{name: "Other", slug: "other", atespace: "other"})

    {eve, _} = Fixtures.member!(other, "eve", "owner")

    on_exit(fn ->
      for {_, pid, _, _} <- DynamicSupervisor.which_children(Bree.Agents.ServerSupervisor),
          do: DynamicSupervisor.terminate_child(Bree.Agents.ServerSupervisor, pid)
    end)

    %{conn: conn, auth: {Fixtures.token!(ada), "acme"}, eve_auth: {Fixtures.token!(eve), "other"}}
  end

  defp api(conn, {token, org}),
    do:
      conn
      |> put_req_header("authorization", "Bearer " <> token)
      |> put_req_header("bree-org", org)

  defp api(conn, token), do: put_req_header(conn, "authorization", token)

  test "task settings: anyone reads them, an owner changes them", %{conn: conn, auth: auth} do
    org = Bree.Repo.system(fn -> Bree.Repo.get_by!(Bree.Accounts.Organization, slug: "acme") end)
    {bob, _} = Fixtures.member!(org, "bob")
    bob_auth = {Fixtures.token!(bob), "acme"}

    assert %{
             "task_settings" => %{
               "pull_request_closed_hours" => 24,
               "inactive_hours" => 336,
               "defaults" => %{"pull_request_closed_hours" => true, "inactive_hours" => true}
             }
           } = conn |> api(bob_auth) |> get("/api/v0/task-settings") |> json_response(200)

    assert conn
           |> api(bob_auth)
           |> patch("/api/v0/task-settings", %{inactive_hours: 48})
           |> json_response(403)

    assert conn
           |> api(auth)
           |> patch("/api/v0/task-settings", %{inactive_hours: 0})
           |> json_response(422)

    assert %{
             "task_settings" => %{
               "inactive_hours" => 48,
               "defaults" => %{"inactive_hours" => false}
             }
           } =
             conn
             |> api(auth)
             |> patch("/api/v0/task-settings", %{inactive_hours: 48})
             |> json_response(200)
  end

  test "requires a valid token", %{conn: conn} do
    assert conn |> get("/api/v0/conversations") |> json_response(401)
    assert conn |> api("Bearer bree_nope") |> get("/api/v0/conversations") |> json_response(401)
  end

  test "creates a conversation and queues a message for its front agent", %{
    conn: conn,
    auth: auth
  } do
    stub(Bree.RunnerMock, :send_acp, fn _, _ -> {:ok, %{}} end)
    stub(Bree.RunnerMock, :stream_log, fn _, _, _, _ -> Process.sleep(20) && :ok end)

    c = conn |> api(auth) |> post("/api/v0/conversations", %{title: "Hi"}) |> json_response(201)
    assert %{"front_agent" => %{"kind" => "front"}, "title" => "Hi"} = c

    r =
      conn
      |> api(auth)
      |> post("/api/v0/conversations/#{c["id"]}/messages", %{body: "hello"})
      |> json_response(202)

    assert %{"message" => %{"source" => "human", "body" => "hello", "status" => "queued"}} = r

    assert %{"tasks" => []} =
             conn |> api(auth) |> get("/api/v0/conversations/#{c["id"]}") |> json_response(200)
  end

  describe "following, when nobody announces what happened" do
    setup do
      stub(Bree.RunnerMock, :send_acp, fn _, _ -> {:ok, %{}} end)
      stub(Bree.RunnerMock, :stream_log, fn _, _, _, _ -> Process.sleep(20) && :ok end)
      :ok
    end

    defp later(fun) do
      Task.start(fn ->
        Process.sleep(100)
        fun.()
      end)
    end

    test "an agent's events are still sent", %{conn: conn, auth: auth} do
      c = conn |> api(auth) |> post("/api/v0/conversations", %{}) |> json_response(201)

      agent =
        Bree.Repo.system(fn -> Bree.Repo.get!(Bree.Agents.Agent, c["front_agent"]["id"]) end)

      later(fn ->
        Bree.Repo.with_org(agent.org_id, fn ->
          Bree.Repo.insert!(%Bree.Agents.Event{
            org_id: agent.org_id,
            agent_id: agent.id,
            seq: 1,
            type: "wake",
            payload: %{"type" => "wake", "seq" => 1}
          })
        end)
      end)

      body =
        conn
        |> api(auth)
        |> get("/api/v0/conversations/#{c["id"]}/events?wait=1")
        |> response(200)

      assert [%{"seq" => 1, "type" => "wake"}] =
               body |> String.split("\n", trim: true) |> Enum.map(&Jason.decode!/1)
    end

    test "other messages to the request don't hold back the recheck", %{conn: conn, auth: auth} do
      c = conn |> api(auth) |> post("/api/v0/conversations", %{}) |> json_response(201)

      agent =
        Bree.Repo.system(fn -> Bree.Repo.get!(Bree.Agents.Agent, c["front_agent"]["id"]) end)

      me = self()

      {:ok, noise} =
        Task.start(fn ->
          Stream.repeatedly(fn -> send(me, :noise) && Process.sleep(2) end) |> Stream.run()
        end)

      on_exit(fn -> Process.exit(noise, :kill) end)

      later(fn ->
        Bree.Repo.with_org(agent.org_id, fn ->
          Bree.Repo.insert!(%Bree.Agents.Event{
            org_id: agent.org_id,
            agent_id: agent.id,
            seq: 1,
            type: "wake",
            payload: %{"type" => "wake", "seq" => 1}
          })
        end)
      end)

      body =
        conn
        |> api(auth)
        |> get("/api/v0/conversations/#{c["id"]}/events?wait=1")
        |> response(200)

      assert [%{"seq" => 1}] =
               body |> String.split("\n", trim: true) |> Enum.map(&Jason.decode!/1)
    end

    test "a draining node isn't ready, and ends the requests it holds open", %{
      conn: conn,
      auth: auth
    } do
      on_exit(fn ->
        :persistent_term.put({Bree.Instance, :draining}, false)

        {:ok, db} =
          Bree.Repo.Postgres.config()
          |> Keyword.take(~w(hostname port username password database)a)
          |> Postgrex.start_link()

        Postgrex.query!(db, "UPDATE core_instances SET draining = false", [])
        GenServer.stop(db)
      end)

      # An instance of an earlier run may not have lapsed yet: this node is alone.
      {:ok, db} =
        Bree.Repo.Postgres.config()
        |> Keyword.take(~w(hostname port username password database)a)
        |> Postgrex.start_link()

      Postgrex.query!(db, "DELETE FROM core_instances WHERE id <> $1", [
        Ecto.UUID.dump!(Bree.Instance.id())
      ])

      GenServer.stop(db)

      c = conn |> api(auth) |> post("/api/v0/conversations", %{}) |> json_response(201)
      assert conn |> get("/readyz") |> response(200)

      # Once its sandbox is set up, the agent's server has nothing under way to give up.
      Enum.find(1..200, fn _ ->
        ready? =
          Bree.Repo.system(fn ->
            Bree.Repo.get!(Bree.Agents.Agent, c["front_agent"]["id"]).status == "ready"
          end)

        ready? || (Process.sleep(10) && false)
      end)

      # With no other node, the agent's server stays where it is.
      assert %{handed: 0, cold: 0, kept: kept} = Bree.Drain.drain()
      assert kept >= 1

      # A request to follow the agent, which would be held for 30 seconds, ends at once.
      began = System.monotonic_time(:millisecond)
      path = "/api/v0/conversations/#{c["id"]}/events?wait=30"
      assert conn |> api(auth) |> get(path) |> response(200)
      assert System.monotonic_time(:millisecond) - began < 2_000
      assert conn |> get("/readyz") |> response(503)
      assert conn |> get("/livez") |> response(200)
    end

    test "a build's end is still sent", %{conn: conn, auth: auth} do
      {org, ada} =
        Bree.Repo.system(fn ->
          org = Bree.Repo.get_by!(Bree.Accounts.Organization, slug: "acme")
          {org, Bree.Repo.get_by!(Bree.Accounts.Principal, org_id: org.id, handle: "ada")}
        end)

      repo = Fixtures.github!(org, ada)

      build =
        Bree.Repo.with_org(org.id, fn ->
          Bree.Repo.insert!(%Bree.Builds.Build{
            org_id: org.id,
            repository_id: repo.id,
            environment: "demo",
            principal_id: ada.id,
            tree: String.duplicate("a", 64),
            digest: "d-demo",
            ref: "refs/heads/main",
            commit: String.duplicate("c", 40),
            status: "building"
          })
        end)

      later(fn ->
        Bree.Repo.with_org(org.id, fn ->
          {:ok, _} = Bree.Builds.mark_failed(build, "stop here")
        end)
      end)

      body =
        conn |> api(auth) |> get("/api/v0/builds/#{build.id}/events") |> response(200)

      assert %{"event" => "build", "build" => %{"status" => "failed"}} =
               body |> String.split("\n", trim: true) |> List.last() |> Jason.decode!()
    end
  end

  test "tasks are started and listed directly; a task names its repository", %{
    conn: conn,
    auth: auth
  } do
    assert %{"tasks" => []} = conn |> api(auth) |> get("/api/v0/tasks") |> json_response(200)

    assert %{"message" => "name the repository to work in" <> _} =
             conn
             |> api(auth)
             |> post("/api/v0/tasks", %{title: "x", instructions: "y"})
             |> json_response(422)
  end

  test "another organization's conversation is not found", %{
    conn: conn,
    auth: auth,
    eve_auth: eve_auth
  } do
    c = conn |> api(auth) |> post("/api/v0/conversations", %{}) |> json_response(201)
    assert conn |> api(eve_auth) |> get("/api/v0/conversations/#{c["id"]}") |> json_response(404)

    assert conn
           |> api(eve_auth)
           |> post("/api/v0/conversations/#{c["id"]}/messages", %{body: "x"})
           |> json_response(404)

    assert %{"conversations" => []} =
             conn |> api(eve_auth) |> get("/api/v0/conversations") |> json_response(200)
  end

  test "a message says whether it reached the agent, to its organization only", %{
    conn: conn,
    auth: auth,
    eve_auth: eve_auth
  } do
    stub(Bree.RunnerMock, :send_acp, fn _, _ -> {:ok, %{}} end)
    stub(Bree.RunnerMock, :stream_log, fn _, _, _, _ -> Process.sleep(20) && :ok end)
    c = conn |> api(auth) |> post("/api/v0/conversations", %{}) |> json_response(201)
    path = "/api/v0/conversations/#{c["id"]}/messages"

    %{"message" => %{"id" => id}} =
      conn |> api(auth) |> post(path, %{body: "hello"}) |> json_response(202)

    org = Bree.Repo.system(fn -> Bree.Repo.get_by!(Bree.Accounts.Organization, slug: "acme") end)

    Bree.Repo.with_org(org.id, fn ->
      Bree.Agents.get_message(c["front_agent"]["id"], id)
      |> Bree.Agents.update_message!(status: "failed", error: "no room")
    end)

    assert %{"message" => %{"id" => ^id, "status" => "failed", "error" => "no room"}} =
             conn |> api(auth) |> get("#{path}/#{id}") |> json_response(200)

    assert conn |> api(eve_auth) |> get("#{path}/#{id}") |> json_response(404)
    assert conn |> api(auth) |> get("#{path}/#{Ecto.UUID.generate()}") |> json_response(404)
    assert conn |> api(auth) |> get("#{path}/nope") |> json_response(404)
  end

  test "an empty message is rejected", %{conn: conn, auth: auth} do
    c = conn |> api(auth) |> post("/api/v0/conversations", %{}) |> json_response(201)

    assert %{"errors" => %{"body" => _}} =
             conn
             |> api(auth)
             |> post("/api/v0/conversations/#{c["id"]}/messages", %{body: ""})
             |> json_response(422)
  end
end
