defmodule BreeWeb.OnboardingFlowTest do
  use BreeWeb.ConnCase, async: true

  alias Bree.Auth.SetupCodes

  @github Bree.Auth.Providers.GitHub

  setup do
    Bree.Fixtures.github_app!()
    :ok
  end

  defp stub_github(id, login, email) do
    Req.Test.stub(@github, fn conn ->
      case conn.request_path do
        "/login/oauth/access_token" ->
          {:ok, body, conn} = Plug.Conn.read_body(conn)

          assert %{"client_id" => "Iv1.test", "client_secret" => "cs-test"} =
                   URI.decode_query(body)

          Req.Test.json(conn, %{access_token: "ghu_test"})

        "/user" ->
          Req.Test.json(conn, %{id: id, login: login, name: String.capitalize(login)})

        "/user/emails" ->
          Req.Test.json(conn, [
            %{email: email, verified: true},
            %{email: "x@unverified.test", verified: false}
          ])
      end
    end)
  end

  defp api(conn, token, org \\ nil) do
    conn = conn |> recycle() |> put_req_header("authorization", "Bearer " <> token)
    if org, do: put_req_header(conn, "bree-org", org), else: conn
  end

  defp csrf(html), do: Regex.run(~r/name="_csrf_token" value="([^"]+)"/, html) |> List.last()

  # The whole browser side of a CLI sign-in: follow the link, sign in with
  # GitHub (stubbed), approve. Returns the CLI's tokens.
  defp sign_in(params, github_id, login, email) do
    device = build_conn() |> post("/api/v0/auth/device", params) |> json_response(200)
    assert device["verification_uri_complete"] =~ "/device?code="

    pending =
      build_conn()
      |> post("/api/v0/auth/token", %{
        grant_type: "urn:ietf:params:oauth:grant-type:device_code",
        device_code: device["device_code"]
      })

    assert json_response(pending, 400)["error"] == "authorization_pending"

    conn = get(build_conn(), "/device", %{code: device["user_code"]})
    assert redirected_to(conn) == "/device"
    conn = get(conn, "/device")
    assert redirected_to(conn) == "/signin"
    conn = get(conn, "/signin")
    assert html_response(conn, 200) =~ "Continue with GitHub"

    conn = get(conn, "/auth/github")
    location = redirected_to(conn)
    assert location =~ "https://github.com/login/oauth/authorize?"

    state =
      location |> URI.parse() |> Map.get(:query) |> URI.decode_query() |> Map.fetch!("state")

    stub_github(github_id, login, email)
    conn = get(conn, "/auth/github/callback", %{code: "c0de", state: state})

    case redirected_to(conn, 302) do
      "/device" ->
        conn = get(conn, "/device")
        html = html_response(conn, 200)
        assert html =~ device["user_code"]
        assert html =~ "bree test on host"
        conn = post(conn, "/device/approve", %{"_csrf_token" => csrf(html)})
        assert html_response(conn, 200) =~ "You&#39;re signed in"

        build_conn()
        |> post("/api/v0/auth/token", %{
          grant_type: "urn:ietf:params:oauth:grant-type:device_code",
          device_code: device["device_code"],
          wait: 1
        })
        |> json_response(200)
    end
  end

  test "a fresh install is set up from the CLI's API and the approval page" do
    code = SetupCodes.issue()

    tokens =
      sign_in(%{client_label: "bree test on host", setup_code: code}, 1, "ada", "ada@acme.test")

    token = tokens["access_token"]
    me = build_conn() |> api(token) |> get("/api/v0/me") |> json_response(200)
    assert me["instance_admin"]
    assert me["web_url"] == "http://www.example.com"
    assert me["emails"] == ["ada@acme.test"]
    assert me["identities"] == [%{"provider" => "github", "login" => "ada"}]

    created = build_conn() |> api(token) |> post("/api/v0/orgs", %{name: "Acme", slug: "acme"})

    assert %{"result" => "created", "organization" => %{"slug" => "acme", "role" => "owner"}} =
             json_response(created, 201)

    again = build_conn() |> api(token) |> post("/api/v0/orgs", %{name: "Acme", slug: "acme"})
    assert json_response(again, 200)["result"] == "unchanged"

    set =
      build_conn()
      |> api(token, "acme")
      |> put("/api/v0/secrets/anthropic", %{value: "sk-ant-oat01-secret"})

    body = json_response(set, 200)
    assert body["secret"]["kind"] == "anthropic_oauth_token"
    assert body["secret"]["model"] == %{"harness" => "claude-code"}
    refute Jason.encode!(body) =~ "sk-ant-oat01-secret"

    bad =
      build_conn() |> api(token, "acme") |> put("/api/v0/secrets/anthropic", %{value: "nope"})

    assert json_response(bad, 422)["error"] == "invalid"

    secret =
      build_conn()
      |> api(token, "acme")
      |> put("/api/v0/secrets/seed-key", %{
        value_base64: Base.encode64("hunter2-seed"),
        grant: %{mount: true}
      })
      |> json_response(200)

    assert %{
             "result" => "set",
             "secret" => %{"name" => "seed-key", "version" => 1, "grant" => %{"mount" => true}}
           } =
             secret

    listed = build_conn() |> api(token, "acme") |> get("/api/v0/secrets") |> json_response(200)

    assert [
             %{"name" => "anthropic", "model" => %{}},
             %{"name" => "seed-key", "version" => 1, "model" => nil}
           ] =
             listed["secrets"]

    refute Jason.encode!(listed) =~ "hunter2"

    model_grant =
      build_conn()
      |> api(token, "acme")
      |> put("/api/v0/secrets/anthropic", %{grant: %{mount: true}})

    assert json_response(model_grant, 422)["message"] =~ "grant only names repositories"

    org = build_conn() |> api(token, "acme") |> get("/api/v0/org") |> json_response(200)
    assert org["runtime"]["status"] == "provisioning"
    assert [%{"provider" => "anthropic"}] = org["models"]
    refute org["ready"]
    refute Jason.encode!(org) =~ "sk-ant-oat01-secret"

    missing_org = build_conn() |> api(token) |> get("/api/v0/members")
    assert json_response(missing_org, 400)["error"] == "org_required"

    members = build_conn() |> api(token, "acme") |> get("/api/v0/members") |> json_response(200)
    assert [%{"handle" => "ada", "role" => "owner"}] = members["members"]

    invited =
      build_conn() |> api(token, "acme") |> post("/api/v0/invitations", %{email: "bob@acme.test"})

    assert json_response(invited, 201)["invitation"]["email"] == "bob@acme.test"

    bob =
      sign_in(%{client_label: "bree test on host", scopes: ["write"]}, 2, "bob", "bob@acme.test")

    bob_token = bob["access_token"]
    assert bob["scope"] == "read write"

    assert build_conn() |> api(bob_token, "acme") |> get("/api/v0/members") |> json_response(404)

    [inv] =
      build_conn()
      |> api(bob_token)
      |> get("/api/v0/me/invitations")
      |> json_response(200)
      |> Map.fetch!("invitations")

    assert inv["organization"]["slug"] == "acme"

    accepted =
      build_conn() |> api(bob_token) |> post("/api/v0/me/invitations/#{inv["id"]}/accept")

    assert json_response(accepted, 200)["membership"]["role"] == "member"

    denied =
      build_conn()
      |> api(bob_token, "acme")
      |> post("/api/v0/invitations", %{email: "c@acme.test"})

    assert json_response(denied, 403)["error"] == "insufficient_scope"

    member_set =
      build_conn()
      |> api(bob_token, "acme")
      |> put("/api/v0/secrets/anthropic", %{value: "sk-ant-api03-x"})

    assert json_response(member_set, 403)["error"] == "insufficient_scope"

    org_create = build_conn() |> api(bob_token) |> post("/api/v0/orgs", %{name: "B", slug: "b"})
    assert json_response(org_create, 403)["error"] == "insufficient_scope"

    refreshed =
      build_conn()
      |> post("/api/v0/auth/token", %{
        grant_type: "refresh_token",
        refresh_token: bob["refresh_token"]
      })
      |> json_response(200)

    assert build_conn() |> api(bob_token) |> get("/api/v0/me") |> json_response(401)

    [session] =
      build_conn()
      |> api(refreshed["access_token"])
      |> get("/api/v0/me/sessions")
      |> json_response(200)
      |> Map.fetch!("sessions")

    assert session["current"] and session["client"] == "bree test on host"

    build_conn()
    |> post("/api/v0/auth/revoke", %{token: refreshed["refresh_token"]})
    |> json_response(200)

    assert build_conn()
           |> api(refreshed["access_token"])
           |> get("/api/v0/me")
           |> json_response(401)
  end

  test "someone without an invitation can't sign up" do
    Bree.Repo.system(fn ->
      user = Bree.Repo.insert!(%Bree.People.User{name: "Admin"})

      Bree.Repo.insert!(%Bree.People.InstanceAdmin{
        user_id: user.id,
        granted_at: DateTime.utc_now()
      })
    end)

    device =
      build_conn() |> post("/api/v0/auth/device", %{client_label: "x"}) |> json_response(200)

    conn = get(build_conn(), "/device", %{code: device["user_code"]})
    conn = conn |> get("/device") |> get("/auth/github")

    state =
      redirected_to(conn)
      |> URI.parse()
      |> Map.get(:query)
      |> URI.decode_query()
      |> Map.fetch!("state")

    stub_github(9, "eve", "eve@evil.test")
    html = conn |> get("/auth/github/callback", %{code: "c", state: state}) |> html_response(403)
    assert html =~ "You need an invitation"
  end

  test "signing out on the approval page keeps the code for whoever signs in next" do
    SetupCodes.issue()
    |> then(
      &sign_in(%{client_label: "bree test on host", setup_code: &1}, 1, "ada", "ada@acme.test")
    )

    device =
      build_conn()
      |> post("/api/v0/auth/device", %{client_label: "bree test on host"})
      |> json_response(200)

    conn =
      get(build_conn(), "/device", %{code: device["user_code"]})
      |> get("/device")
      |> get("/auth/github")

    state =
      redirected_to(conn)
      |> URI.parse()
      |> Map.get(:query)
      |> URI.decode_query()
      |> Map.fetch!("state")

    stub_github(1, "ada", "ada@acme.test")
    conn = conn |> get("/auth/github/callback", %{code: "c", state: state}) |> get("/device")
    html = html_response(conn, 200)
    assert html =~ "Ada"

    conn = post(conn, "/signout", %{"_csrf_token" => csrf(html)})
    assert redirected_to(conn) == "/signin"
    assert conn |> get("/device") |> redirected_to() == "/signin"
  end

  test "a callback with the wrong state is refused" do
    conn = get(build_conn(), "/auth/github")

    html =
      conn |> get("/auth/github/callback", %{code: "c", state: "forged"}) |> html_response(403)

    assert html =~ "stale"
  end

  test "the API tells the CLI its supported versions and refuses bad requests" do
    conn =
      build_conn()
      |> post("/api/v0/auth/device", %{client_label: "x", setup_code: "BCDF-GHJK-LMNP"})

    assert json_response(conn, 400)["error"] == "invalid_setup_code"
    assert get_resp_header(conn, "bree-cli-minimum-version") == ["0.0.0"]

    assert build_conn() |> get("/api/v0/me") |> json_response(401)
  end

  test "pages are dark by default and carry a strict content security policy" do
    conn = get(build_conn(), "/signin")
    assert html_response(conn, 200) =~ ~s(data-theme="dark")
    [csp] = get_resp_header(conn, "content-security-policy")
    assert csp =~ "default-src 'none'" and csp =~ "script-src 'nonce-"
  end
end
