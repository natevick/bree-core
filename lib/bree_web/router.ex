defmodule BreeWeb.Router do
  use BreeWeb, :router

  pipeline :api do
    plug :accepts, ["json"]
    plug BreeWeb.Plugs.CLIVersion
  end

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :protect_from_forgery
    plug :put_secure_browser_headers
  end

  pipeline :mcp do
    plug BreeWeb.MCP.Auth
  end

  pipeline :api_auth do
    plug BreeWeb.Plugs.ApiAuth
  end

  pipeline :app_auth do
    plug BreeWeb.Plugs.AppAuth
  end

  pipeline :org do
    plug BreeWeb.Plugs.OrgScope
  end

  scope "/api/v0", BreeWeb.Api do
    pipe_through :api

    post "/auth/device", AuthController, :device
    post "/auth/token", AuthController, :token
    post "/auth/revoke", AuthController, :revoke
    post "/apps/token", AppTokenController, :token
  end

  scope "/api/v0/app", BreeWeb.Api do
    pipe_through [:api, :app_auth]

    get "/conversation", AppConversationController, :show
    post "/conversation/messages", AppConversationController, :message
    get "/approvals", AppApprovalController, :index
    post "/approvals/:id/approve", AppApprovalController, :approve
    post "/approvals/:id/decline", AppApprovalController, :decline
    get "/conversation/events", AppConversationController, :events
    post "/link", AppConversationController, :link
  end

  scope "/api/v0", BreeWeb.Api do
    pipe_through [:api, :api_auth]

    get "/me", MeController, :show
    get "/me/invitations", MeController, :invitations
    post "/me/invitations/:id/accept", MeController, :accept_invitation
    get "/me/sessions", MeController, :sessions
    delete "/me/sessions/:id", MeController, :revoke_session

    get "/orgs", OrgController, :index
    post "/orgs", OrgController, :create
    post "/slack/app", SlackController, :create_app
    patch "/slack/app", SlackController, :update_app
    post "/git/app/webhook", GitAppController, :webhook
  end

  scope "/api/v0", BreeWeb.Api do
    pipe_through [:api, :api_auth, :org]

    get "/org", CurrentOrgController, :show
    get "/slack", SlackController, :show
    get "/slack/channels", SlackController, :channels
    delete "/slack/connections/:team_id", SlackController, :disconnect
    get "/git/connections", GitController, :connections
    post "/git/connections/:provider", GitController, :connect
    get "/git/repositories", GitController, :repositories
    post "/git/repositories", GitController, :add_repository
    patch "/git/repositories", GitController, :update_repository
    get "/git/repositories/builds", BuildController, :index
    post "/git/repositories/builds", BuildController, :create
    get "/builds/:id", BuildController, :show
    get "/builds/:id/events", BuildController, :events
    delete "/builds/:id", BuildController, :delete
    post "/builds/:id/approve", BuildController, :approve
    get "/build-approvals", BuildController, :approvals
    delete "/build-approvals/:id", BuildController, :revoke
    get "/build-settings", BuildSettingsController, :show
    patch "/build-settings", BuildSettingsController, :update
    get "/tool-caches", ToolCacheController, :index
    delete "/tool-caches/:name", ToolCacheController, :delete
    post "/environments/validate", SourceController, :validate
    post "/org/runtime/retry", CurrentOrgController, :retry
    get "/members", MemberController, :index
    get "/catalog", CatalogController, :index
    get "/secrets", SecretController, :index
    get "/secrets/:name", SecretController, :show
    put "/secrets/:name", SecretController, :put
    delete "/secrets/:name", SecretController, :delete
    get "/invitations", InvitationController, :index
    post "/invitations", InvitationController, :create
    delete "/invitations/:id", InvitationController, :delete

    get "/conversations", ConversationController, :index
    post "/conversations", ConversationController, :create
    get "/conversations/:id", ConversationController, :show
    post "/conversations/:id/messages", ConversationController, :message
    get "/conversations/:id/messages/:message_id", ConversationController, :show_message
    get "/conversations/:id/events", ConversationController, :events

    get "/task-settings", TaskSettingsController, :show
    patch "/task-settings", TaskSettingsController, :update
    get "/tasks", TaskController, :index
    post "/tasks", TaskController, :create
    get "/tasks/:id", TaskController, :show
    post "/tasks/:id/messages", TaskController, :message
    get "/tasks/:id/messages/:message_id", TaskController, :show_message
    post "/tasks/:id/stop", TaskController, :stop
    post "/tasks/:id/cancel", TaskController, :cancel
    get "/tasks/:id/events", TaskController, :events
    get "/activity", ActivityController, :show
    get "/extension-settings", ExtensionSettingsController, :show
    patch "/extension-settings", ExtensionSettingsController, :update
    get "/extension-hosting", ExtensionController, :hosting
    put "/extension-hosting", ExtensionController, :hosting_set
    delete "/extension-hosting", ExtensionController, :hosting_off
    get "/extensions", ExtensionController, :index
    post "/extensions", ExtensionController, :create
    get "/extensions/:name", ExtensionController, :show
    post "/extensions/:name/pause", ExtensionController, :pause
    post "/extensions/:name/resume", ExtensionController, :resume
    get "/extensions/:name/workflow-instances", ExtensionController, :workflow_instances
    patch "/extensions/:name/limits", ExtensionController, :limits
    post "/extensions/:name/prune", ExtensionController, :prune
    post "/extension-versions/:id/approve", ExtensionController, :approve
    post "/extension-versions/:id/decline", ExtensionController, :decline
    get "/workflow-instances/:id", ExtensionController, :workflow_instance
    post "/workflow-instances/:id/unpark", ExtensionController, :unpark
    get "/event-types", ExtensionController, :event_types
    get "/event-samples", ExtensionController, :event_samples
    get "/tasks/:id/environment", TaskController, :environment
    get "/tasks/:id/network", TaskController, :network
    get "/network", NetworkController, :show
    patch "/network", NetworkController, :update
    post "/network/rules", NetworkController, :add_rule
    delete "/network/rules/:id", NetworkController, :remove_rule
    get "/network/requests", NetworkController, :requests
    get "/network/requests/:id", NetworkController, :request
    post "/network/requests/:id/approve", NetworkController, :approve
    post "/network/requests/:id/decline", NetworkController, :decline
    get "/mcp-servers", MCPServerController, :index
    post "/mcp-servers", MCPServerController, :create
    get "/mcp-servers/:name", MCPServerController, :show
    patch "/mcp-servers/:name", MCPServerController, :update
    delete "/mcp-servers/:name", MCPServerController, :delete
    post "/mcp-servers/:name/refresh", MCPServerController, :refresh
    get "/mcp-servers/:name/authorization", MCPServerController, :authorization
    delete "/mcp-servers/:name/authorization", MCPServerController, :unlink
    get "/tool-policy", ToolPolicyController, :show
    patch "/tool-policy", ToolPolicyController, :update
    patch "/tool-policy/servers/:name", ToolPolicyController, :update_server
    post "/tool-policy/rules", ToolPolicyController, :add_rule
    delete "/tool-policy/rules/:id", ToolPolicyController, :remove_rule
    post "/tool-policy/check", ToolPolicyController, :check
    get "/approvals", ApprovalController, :index
    get "/approvals/:id", ApprovalController, :show
    post "/approvals/:id/approve", ApprovalController, :approve
    post "/approvals/:id/decline", ApprovalController, :decline
    get "/apps", AppController, :index
    post "/apps", AppController, :create
    get "/apps/:name", AppController, :show
    patch "/apps/:name", AppController, :update
    put "/apps/:name/access", AppController, :put_access
    delete "/apps/:name/access", AppController, :delete_access
    post "/apps/:name/disable", AppController, :disable
    post "/apps/:name/enable", AppController, :enable
    get "/profiles", ProfileController, :index
    put "/profiles/default", ProfileController, :put_default
    get "/profiles/:name", ProfileController, :show
    post "/profiles/:name/versions", ProfileController, :publish
    post "/profiles/:name/versions/:number/activate", ProfileController, :activate
    post "/profiles/:name/versions/:number/withdraw", ProfileController, :withdraw
    post "/profiles/:name/trials", ProfileController, :start_trial
    get "/profiles/:name/trials/:id", ProfileController, :trial
    put "/profiles/:name/addition", ProfileController, :put_addition
    put "/slack/channels/:id/profile", ProfileController, :put_channel
  end

  # Extension workers' actions (ADR 0030), authenticated by a delivery's lease token.
  scope "/ext/v1", BreeWeb.Ext do
    pipe_through :api
    post "/*action", ActionController, :call_action
  end

  scope "/internal/v0", BreeWeb.Internal do
    pipe_through :api
    post "/credentials", CredentialController, :fetch
    post "/git/authorize", GitGatewayController, :authorize
    post "/git/report", GitGatewayController, :report
  end

  scope "/mcp", BreeWeb do
    pipe_through :mcp
    post "/", MCPController, :post
  end

  scope "/mcp", BreeWeb do
    get "/", MCPController, :method_not_allowed
    delete "/", MCPController, :method_not_allowed
  end

  # POC: a dev-only debugging page. Delete with lib/bree_web/poc and priv/poc.
  if Application.compile_env(:bree, :dev_routes) do
    pipeline :poc do
      plug :fetch_session
    end

    scope "/poc", BreeWeb.POC do
      pipe_through :poc
      get "/", Controller, :index
      get "/token", Controller, :token
      get "/logs", Controller, :logs
    end
  end

  # Static files: the browser pipeline's forgery protection refuses scripts.
  scope "/", BreeWeb do
    get "/activity/assets/:file", ActivityPageController, :asset
  end

  scope "/", BreeWeb do
    pipe_through :browser

    get "/activity", ActivityPageController, :show
    get "/activity/token", ActivityPageController, :token
    get "/conversations/:id", ConversationPageController, :show

    post "/conversations/:id/approvals/:approval_id/:decision",
         ConversationPageController,
         :decide

    post "/conversations/:id/tasks/:task_id/:action", ConversationPageController, :task
    get "/device", DeviceController, :show
    post "/device", DeviceController, :lookup
    post "/device/approve", DeviceController, :approve
    post "/device/deny", DeviceController, :deny

    get "/invite/:token", InviteController, :show
    get "/invite/:token/signin", InviteController, :sign_in
    post "/invite/:token/accept", InviteController, :accept
    get "/app-link/:token", AppLinkController, :show
    get "/app-link/:token/signin", AppLinkController, :sign_in
    post "/app-link/:token/confirm", AppLinkController, :confirm
    get "/signin", SignInController, :new
    get "/signin/done", SignInController, :done
    post "/signout", SignInController, :delete
    get "/link/:provider", GitLinkController, :start
    get "/link/:provider/callback", GitLinkController, :callback
    get "/mcp-servers/link/:org/:name", MCPLinkController, :start
    get "/mcp-servers/oauth/callback", MCPLinkController, :callback
    get "/slack/install", SlackController, :install
    get "/slack/installed", SlackController, :installed
    get "/slack/link", SlackController, :link
    get "/slack/linked", SlackController, :linked
    get "/git/:provider/app/new", GitAppController, :new
    get "/git/:provider/app/created", GitAppController, :created
    get "/auth/dev/form", SignInController, :dev_form
    get "/auth/:provider", SignInController, :start
    get "/auth/:provider/callback", SignInController, :callback
    post "/auth/:provider/callback", SignInController, :callback
  end
end
