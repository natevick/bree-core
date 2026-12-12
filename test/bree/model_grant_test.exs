defmodule Bree.ModelGrantTest do
  use Bree.DataCase, async: false

  import Ecto.Query
  import Mox
  alias Bree.{Credentials, Fixtures, Models, Repo, Scope, Secrets}
  alias Bree.Agents.{Agent, Provisioner}
  alias Bree.Git.Repository

  setup :set_mox_global
  setup :verify_on_exit!

  @openai "sk-live-openai"
  @grant %{"repositories" => ["acme/api"]}

  defp repository!(org, owner, "acme"), do: Fixtures.github!(org, owner)

  defp repository!(org, owner, _slug) do
    Repo.with_org(org.id, fn ->
      conn =
        Repo.insert!(%Bree.Git.Connection{
          org_id: org.id,
          provider: "github",
          host: "github.com",
          external_id: "8",
          account: "acme",
          created_by_id: owner.id
        })

      Repo.insert!(%Repository{
        org_id: org.id,
        connection_id: conn.id,
        provider: "github",
        host: "github.com",
        external_id: "557",
        path: "acme/api",
        default_branch: "main"
      })
    end)
  end

  defp org!(slug) do
    {:ok, org} =
      Fixtures.create_organization(%{name: slug, slug: slug, atespace: "bree-" <> slug})

    {_, owner} = Fixtures.member!(org, "ada", "owner")
    {_, member} = Fixtures.member!(org, "bob", "member")
    repo = repository!(org, owner, slug)

    Repo.with_org(org.id, fn ->
      scope = Scope.new(org, owner)
      {:ok, _} = Secrets.set(scope, "anthropic", "sk-ant-api03-#{slug}", nil)
      {:ok, _} = Secrets.set(scope, "openai", @openai <> "-" <> slug, nil)

      web =
        Repo.insert!(%Repository{
          org_id: org.id,
          connection_id: repo.connection_id,
          provider: "github",
          host: "github.com",
          external_id: "556",
          path: "acme/web",
          default_branch: "main"
        })

      conv =
        Repo.insert!(%Bree.Conversations.Conversation{org_id: org.id, created_by_id: owner.id})

      agent = fn kind, harness, actor, repository ->
        a =
          Repo.insert!(%Agent{
            org_id: org.id,
            conversation_id: conv.id,
            kind: kind,
            harness: harness,
            actor_name: actor,
            status: "ready"
          })

        if repository do
          Repo.insert!(%Bree.Tasks.Task{
            org_id: org.id,
            conversation_id: conv.id,
            agent_id: a.id,
            requested_by_id: owner.id,
            repository_id: repository.id,
            ref: "refs/heads/main",
            commit: String.duplicate("c", 40),
            title: "t",
            intent: "i",
            status: "working"
          })
        end

        a
      end

      %{
        org: org,
        scope: scope,
        member: Scope.new(org, member),
        api_task: agent.("task", "claude-code", slug <> "-api", repo),
        web_task: agent.("task", "claude-code", slug <> "-web", web),
        codex_task: agent.("task", "codex", slug <> "-codex", repo),
        front: agent.("front", "claude-code", slug <> "-front", nil)
      }
    end)
  end

  setup do
    stub(Bree.SubstrateMock, :put_egress_policy, fn _, _, _ -> {:ok, %{}} end)
    %{acme: org!("acme"), other: org!("other")}
  end

  defp actor(org, name), do: "spiffe://substrate-actor.local/actor/bree-#{org.org.slug}/#{name}"
  defp uri(org), do: Models.credential_uri(org.org.id, "openai")

  defp grant!(ctx, grant \\ @grant) do
    Repo.with_org(ctx.org.id, fn ->
      {:ok, secret} = Secrets.set(ctx.scope, "openai", nil, grant, grant: true)
      secret
    end)
  end

  defp resolve(org, name), do: Credentials.resolve(uri(org), actor(org, name))

  defp rules(ctx, agent) do
    Repo.with_org(ctx.org.id, fn ->
      {:ok, _, rules} = Provisioner.rules(agent, Provisioner.repository(agent))
      rules
    end)
  end

  defp rules_for(rules, host),
    do: Enum.filter(rules, &match?(%{https: %{hostnames: [^host]}}, &1))

  describe "setting a model credential's grant" do
    test "an owner grants it to named repositories, which is audited", %{acme: a} do
      assert %{grant: @grant} = grant!(a)

      event =
        Repo.with_org(a.org.id, fn ->
          Repo.one!(from e in Bree.Audit.Event, where: e.action == "secret.granted")
        end)

      assert event.data == %{"name" => "openai", "grant" => @grant}
      assert event.principal_id == a.scope.principal.id
    end

    test "only an owner sets or clears it", %{acme: a} do
      Repo.with_org(a.org.id, fn ->
        assert {:error, :not_an_owner} =
                 Secrets.set(a.member, "openai", nil, @grant, grant: true)

        grant!(a)
        assert {:error, :not_an_owner} = Secrets.set(a.member, "openai", nil, nil, grant: true)
        assert %{grant: @grant} = Secrets.get(a.org.id, "openai")
      end)
    end

    test "there is no all-repositories form", %{acme: a} do
      Repo.with_org(a.org.id, fn ->
        for grant <- [%{}, %{"repositories" => []}, %{"repositories" => nil}] do
          assert {:error, {:invalid_grant, "a model credential's grant" <> _}} =
                   Secrets.set(a.scope, "openai", nil, grant, grant: true)
        end

        assert %{grant: nil} = Secrets.get(a.org.id, "openai")
      end)
    end

    test "it names connected repositories only", %{acme: a} do
      Repo.with_org(a.org.id, fn ->
        assert {:error, {:unknown_repository, "acme/nope"}} =
                 Secrets.set(a.scope, "openai", nil, %{"repositories" => ["acme/nope"]},
                   grant: true
                 )
      end)
    end

    test "it can't change the credential's host or header", %{acme: a} do
      Repo.with_org(a.org.id, fn ->
        for extra <- [
              %{
                "egress" => %{
                  "hosts" => ["evil.example.com"],
                  "header" => "X",
                  "for" => ["agents"]
                }
              },
              %{"mount" => true},
              %{"images" => %{"registries" => ["ghcr.io"], "username" => "u"}},
              %{"refs" => "any"}
            ] do
          assert {:error, :model_grant} =
                   Secrets.set(a.scope, "openai", nil, Map.merge(@grant, extra), grant: true)
        end

        assert %{grant: nil} = Secrets.get(a.org.id, "openai")
      end)
    end

    test "a value without a grant keeps it; clearing it is audited", %{acme: a} do
      grant!(a)

      Repo.with_org(a.org.id, fn ->
        assert {:ok, %{grant: @grant, version: 2}} =
                 Secrets.set(a.scope, "openai", "sk-replaced", nil)

        assert {:ok, %{grant: nil}} = Secrets.set(a.scope, "openai", nil, nil, grant: true)

        assert 2 =
                 Repo.aggregate(
                   from(e in Bree.Audit.Event, where: e.action == "secret.granted"),
                   :count
                 )
      end)
    end

    test "a grant needs the credential to exist, and a bare set needs a value", %{acme: a} do
      Repo.with_org(a.org.id, fn ->
        assert {:error, :no_value} = Secrets.set(a.scope, "openai", nil, nil)
        {:ok, _} = Secrets.remove(a.scope, "openai")

        assert {:error, :no_value} = Secrets.set(a.scope, "openai", nil, @grant, grant: true)

        assert {:ok, %{grant: @grant}} =
                 Secrets.set(a.scope, "openai", "sk-new", @grant, grant: true)
      end)
    end

    test "removing the credential removes its grant", %{acme: a} do
      grant!(a)

      Repo.with_org(a.org.id, fn ->
        {:ok, _} = Secrets.remove(a.scope, "openai")
        {:ok, secret} = Secrets.set(a.scope, "openai", "sk-new", nil)
        assert secret.grant == nil
      end)

      assert {:error, :forbidden} = resolve(a, "acme-api")
    end
  end

  describe "the per-request check" do
    test "agents of the harness resolve it without a grant", %{acme: a} do
      assert {:ok, "sk-live-openai-acme"} = resolve(a, "acme-codex")
      assert {:error, :forbidden} = resolve(a, "acme-api")
    end

    test "a task agent in a granted repository resolves it, whatever its harness", %{acme: a} do
      grant!(a)
      assert {:ok, "sk-live-openai-acme"} = resolve(a, "acme-api")
    end

    test "a task agent in another repository doesn't", %{acme: a} do
      grant!(a)
      assert {:error, :forbidden} = resolve(a, "acme-web")
    end

    test "a repository matches by its whole path only" do
      assert Bree.Secrets.Grant.allows_model?(@grant, "acme/api")

      for path <- ["acme/api-internal", "acme/ap", "evil/acme/api", "acme/api/web", "", nil] do
        refute Bree.Secrets.Grant.allows_model?(@grant, path), inspect(path)
      end
    end

    test "a front agent doesn't, whatever the grant says", %{acme: a} do
      grant!(a)
      assert {:error, :forbidden} = resolve(a, "acme-front")
    end

    test "another organization's agent gets its own organization's credential or nothing",
         %{acme: a, other: o} do
      grant!(a)
      assert {:error, :forbidden} = resolve(o, "other-api")

      grant!(o)
      assert {:ok, "sk-live-openai-other"} = resolve(o, "other-api")
      assert {:error, :forbidden} = Credentials.resolve(uri(a), actor(o, "other-api"))
    end

    test "the next request after clearing the grant is refused", %{acme: a} do
      grant!(a)
      assert {:ok, _} = resolve(a, "acme-api")
      grant!(a, nil)
      assert {:error, :forbidden} = resolve(a, "acme-api")
    end

    test "the next request after removing the credential is refused", %{acme: a} do
      grant!(a)
      Repo.with_org(a.org.id, fn -> {:ok, _} = Secrets.remove(a.scope, "openai") end)
      assert {:error, :forbidden} = resolve(a, "acme-api")
    end

    test "a replaced value is the one resolved", %{acme: a} do
      grant!(a)

      Repo.with_org(a.org.id, fn ->
        {:ok, _} = Secrets.set(a.scope, "openai", "sk-rotated", nil)
      end)

      assert {:ok, "sk-rotated"} = resolve(a, "acme-api")
    end

    test "an own secret whose grant only names repositories gives nothing", %{acme: a} do
      Repo.with_org(a.org.id, fn ->
        {:ok, _} = Secrets.set(a.scope, "linear", "tok", @grant, grant: true)
      end)

      assert {:error, :forbidden} =
               Credentials.resolve(
                 Models.credential_uri(a.org.id, "linear"),
                 actor(a, "acme-api")
               )
    end
  end

  describe "agents' egress rules" do
    test "a task agent in a granted repository gets the credential's own host and header",
         %{acme: a} do
      grant!(a)

      assert [
               %{
                 https: %{
                   effects: %{
                     replace_headers: [
                       %{
                         header: "Authorization",
                         prefix: "Bearer ",
                         credential_uri: credential_uri
                       }
                     ]
                   }
                 }
               }
             ] = rules(a, a.api_task) |> rules_for("api.openai.com")

      assert credential_uri == uri(a)
    end

    test "agents elsewhere get no rule for it", %{acme: a, other: o} do
      grant!(a)

      for {ctx, agent} <- [{a, a.web_task}, {a, a.front}, {o, o.api_task}] do
        assert [] = rules(ctx, agent) |> rules_for("api.openai.com")
      end
    end

    test "an agent of the harness has one rule for the host, granted or not", %{acme: a} do
      assert [_] = rules(a, a.codex_task) |> rules_for("api.openai.com")
      grant!(a)
      assert [_] = rules(a, a.codex_task) |> rules_for("api.openai.com")
    end

    test "running agents get the new policy when the grant is set, cleared and removed",
         %{acme: a} do
      test = self()

      stub(Bree.SubstrateMock, :put_egress_policy, fn "bree-acme", actor, rules ->
        send(test, {:policy, actor, rules_for(rules, "api.openai.com")})
        {:ok, %{}}
      end)

      grant!(a)
      assert_received {:policy, "acme-api", [_]}
      assert_received {:policy, "acme-web", []}

      grant!(a, nil)
      assert_received {:policy, "acme-api", []}

      grant!(a)
      assert_received {:policy, "acme-api", [_]}
      Repo.with_org(a.org.id, fn -> {:ok, _} = Secrets.remove(a.scope, "openai") end)
      assert_received {:policy, "acme-api", []}
    end

    test "a grant that changes nothing for agents writes no policy", %{acme: a} do
      expect(Bree.SubstrateMock, :put_egress_policy, 0, fn _, _, _ -> {:ok, %{}} end)
      Repo.with_org(a.org.id, fn -> {:ok, _} = Secrets.set(a.scope, "openai", "sk-new", nil) end)
    end
  end

  describe "provider hosts" do
    test "an own secret still can't name a model provider's host", %{acme: a} do
      Repo.with_org(a.org.id, fn ->
        assert {:error, {:invalid_grant, "api.openai.com is a model provider's host" <> _}} =
                 Secrets.set(
                   a.scope,
                   "openai-2",
                   "tok",
                   %{
                     "egress" => %{
                       "hosts" => ["api.openai.com"],
                       "header" => "Authorization",
                       "for" => ["agents"]
                     }
                   },
                   grant: true
                 )
      end)
    end

    test "no own secret can take a model credential's name", %{acme: a} do
      Repo.with_org(a.org.id, fn ->
        assert {:error, :model_grant} =
                 Secrets.set(
                   a.scope,
                   "openai",
                   "tok",
                   %{
                     "egress" => %{
                       "hosts" => ["api.example.com"],
                       "header" => "Authorization",
                       "for" => ["agents"]
                     }
                   },
                   grant: true
                 )
      end)
    end
  end
end
