defmodule BreeWeb.ModelGrantApiTest do
  use BreeWeb.ConnCase, async: false

  import Mox
  alias Bree.Fixtures

  setup :set_mox_global

  setup %{conn: conn} do
    stub(Bree.SubstrateMock, :put_egress_policy, fn _, _, _ -> {:ok, %{}} end)

    {:ok, org} =
      Fixtures.create_organization(%{name: "Acme", slug: "acme", atespace: "bree-acme"})

    {ada, owner} = Fixtures.member!(org, "ada", "owner")
    Fixtures.github!(org, owner)

    conn =
      conn
      |> put_req_header("authorization", "Bearer " <> Fixtures.token!(ada))
      |> put_req_header("bree-org", "acme")

    %{conn: conn}
  end

  defp put_openai(conn, params),
    do: put(conn, "/api/v0/secrets/openai", params)

  test "an owner grants the credential to a repository, and clears the grant", %{conn: conn} do
    grant = %{repositories: ["acme/api"]}

    set =
      put_openai(conn, %{value_base64: Base.encode64("sk-live-openai"), grant: grant})
      |> json_response(200)

    assert %{"name" => "openai", "grant" => %{"repositories" => ["acme/api"]}} = set["secret"]
    refute Jason.encode!(set) =~ "sk-live-openai"

    shown = conn |> get("/api/v0/secrets/openai") |> json_response(200)
    assert shown["secret"]["grant"] == %{"repositories" => ["acme/api"]}

    cleared = put_openai(conn, %{grant: nil}) |> json_response(200)
    assert %{"result" => "granted", "secret" => %{"grant" => nil}} = cleared
  end

  test "a grant that isn't repositories or names an unconnected one is refused", %{conn: conn} do
    put_openai(conn, %{value_base64: Base.encode64("sk-live-openai")}) |> json_response(200)

    unknown = put_openai(conn, %{grant: %{repositories: ["acme/nope"]}}) |> json_response(422)
    assert unknown["message"] =~ "acme/nope"

    empty = put_openai(conn, %{grant: %{repositories: []}}) |> json_response(422)
    assert empty["message"] =~ "at least one repository"
  end
end
