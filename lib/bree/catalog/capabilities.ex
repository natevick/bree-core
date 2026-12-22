defmodule Bree.Catalog.Capabilities do
  @moduledoc """
  What people do through the CLI and the API that no platform tool does
  (ADR 0013). Platform tools describe themselves; these are the rest. Every
  route of the API appears in a tool's or one of these entries' `api`, which a
  test checks against the router.
  """

  alias Bree.Catalog.Entry

  @entries [
    %{
      id: "sign-in",
      section: :people,
      title: "Sign in and sessions",
      what:
        "Sign in to Bree from the CLI, see and revoke your sessions, link accounts at other providers.",
      when: "Before using the CLI, or to link a GitHub account so Bree can act as you there.",
      keywords: ["login", "logout", "auth", "token", "link account", "github account"],
      cli: ["bree auth login", "bree auth status", "bree auth link github", "bree auth sessions"],
      api: [
        "POST /api/v0/auth/device",
        "POST /api/v0/auth/token",
        "POST /api/v0/auth/revoke",
        "GET /api/v0/me",
        "GET /api/v0/me/sessions",
        "DELETE /api/v0/me/sessions/:id"
      ]
    },
    %{
      id: "organizations",
      section: :people,
      title: "Organizations",
      what:
        "Create an organization, see whether it's ready (runtime and model access), retry its runtime.",
      when:
        "When setting up Bree, or when agents can't start because the organization isn't ready.",
      keywords: ["org", "setup", "runtime", "ready", "tenant"],
      cli: ["bree orgs create", "bree orgs show", "bree orgs list", "bree orgs retry"],
      api: [
        "GET /api/v0/orgs",
        "POST /api/v0/orgs",
        "GET /api/v0/org",
        "POST /api/v0/org/runtime/retry"
      ]
    },
    %{
      id: "people",
      section: :people,
      title: "Members and invitations",
      what: "List the organization's members, invite people, accept or revoke invitations.",
      when: "When someone new should work with Bree, or to see who's an owner.",
      keywords: ["invite", "members", "team", "owner", "add person", "teammate"],
      cli: [
        "bree members list",
        "bree invites create",
        "bree invites list",
        "bree invites accept"
      ],
      api: [
        "GET /api/v0/members",
        "GET /api/v0/invitations",
        "POST /api/v0/invitations",
        "DELETE /api/v0/invitations/:id",
        "GET /api/v0/me/invitations",
        "POST /api/v0/me/invitations/:id/accept"
      ]
    },
    %{
      id: "model-access",
      section: :people,
      title: "Model access",
      what:
        "Give the organization's agents a model: an Anthropic API key or Claude token for Claude Code, an OpenAI key for Codex.",
      when: "When agents can't start because the organization has no model credential.",
      keywords: ["model", "anthropic", "openai", "claude", "codex", "api key"],
      cli: ["bree secrets set anthropic", "bree secrets set openai"],
      api: ["PUT /api/v0/secrets/:name"]
    },
    %{
      id: "secrets",
      section: :people,
      title: "Secrets and credentials for agents and builds",
      what:
        "Store a secret and grant it: agents' HTTPS requests to named hosts carry it (they never see it), builds receive it, or the builder pulls images with it.",
      when:
        "When an agent needs to call an API that needs a key or token, such as Linear's, or a build needs a private registry.",
      keywords: [
        "api key",
        "token",
        "credential",
        "secret",
        "linear",
        "authenticate",
        "private registry"
      ],
      cli: ["bree secrets set <name>", "bree secrets grant <name>", "bree secrets list"],
      api: [
        "GET /api/v0/secrets",
        "GET /api/v0/secrets/:name",
        "PUT /api/v0/secrets/:name",
        "DELETE /api/v0/secrets/:name"
      ]
    },
    %{
      id: "slack",
      section: :slack,
      title: "Connect Slack",
      what:
        "Create the install's Slack app, connect a workspace to the organization, link your Slack account, disconnect.",
      when: "When Bree should work in Slack, or act on what a person says there.",
      keywords: ["slack", "chat", "workspace", "connect", "install", "link"],
      cli: [
        "bree slack app create",
        "bree slack connect",
        "bree slack link",
        "bree slack status",
        "bree slack disconnect <workspace-id>"
      ],
      api: [
        "POST /api/v0/slack/app",
        "PATCH /api/v0/slack/app",
        "GET /api/v0/slack",
        "DELETE /api/v0/slack/connections/:team_id"
      ]
    },
    %{
      id: "git-connect",
      section: :repositories,
      title: "Connect GitHub",
      what:
        "Connect a GitHub account or organization through the install's GitHub App, after linking your own account.",
      when: "Before adding repositories, or when Bree can't see a repository.",
      keywords: ["github", "connect", "git", "install app", "access"],
      cli: ["bree auth link github", "bree git connect github", "bree git connections"],
      api: [
        "GET /api/v0/git/connections",
        "POST /api/v0/git/connections/:provider",
        "POST /api/v0/git/app/webhook"
      ]
    },
    %{
      id: "repositories",
      section: :repositories,
      title: "Add repositories and set push branches",
      what:
        "Add a repository a connection can reach, so tasks can work in it, and set which branches Bree may push to.",
      when:
        "When a task should work in a repository Bree doesn't have, or a push to a branch is refused.",
      keywords: ["repo", "add repository", "push", "branches", "protected", "refused"],
      cli: [
        "bree git repos add <owner/name>",
        "bree git repos set <owner/name> --push-branches <pattern>"
      ],
      api: ["POST /api/v0/git/repositories", "PATCH /api/v0/git/repositories"]
    },
    %{
      id: "builds",
      section: :environments,
      title: "Environment builds",
      what:
        "Follow, cancel and approve environment builds, and list a repository's recent builds.",
      when: "When a build waits for an owner's approval, or to see why one failed.",
      keywords: ["build", "approve", "failed build", "logs", "prebuild"],
      cli: [
        "bree git repos builds <owner/name>",
        "bree builds follow <id>",
        "bree builds approve <id>",
        "bree builds cancel <id>",
        "bree builds approvals"
      ],
      api: [
        "GET /api/v0/git/repositories/builds",
        "GET /api/v0/builds/:id/events",
        "DELETE /api/v0/builds/:id",
        "POST /api/v0/builds/:id/approve",
        "GET /api/v0/build-approvals",
        "DELETE /api/v0/build-approvals/:id"
      ]
    },
    %{
      id: "build-settings",
      section: :environments,
      title: "Build settings and tool caches",
      what: "The organization's build settings, and the tool caches builds share.",
      when: "When builds are slow or a cache holds something stale.",
      keywords: ["cache", "settings", "slow build", "evict"],
      cli: ["bree environments settings", "bree environments tool-caches"],
      api: [
        "GET /api/v0/build-settings",
        "PATCH /api/v0/build-settings",
        "GET /api/v0/tool-caches",
        "DELETE /api/v0/tool-caches/:name"
      ]
    },
    %{
      id: "conversations",
      section: :tasks,
      title: "Conversations",
      what:
        "Talk to Bree from the CLI or the API: start a conversation, send messages, watch the replies.",
      when: "To work with Bree outside Slack.",
      keywords: ["chat", "talk", "message", "cli", "conversation"],
      cli: [
        "bree conversations new",
        "bree conversations say <id>",
        "bree conversations watch <id>"
      ],
      api: [
        "GET /api/v0/conversations",
        "POST /api/v0/conversations",
        "GET /api/v0/conversations/:id",
        "POST /api/v0/conversations/:id/messages",
        "GET /api/v0/conversations/:id/messages/:message_id",
        "GET /api/v0/conversations/:id/events"
      ]
    },
    %{
      id: "task-settings",
      section: :tasks,
      title: "When tasks expire",
      what:
        "How long after its pull request closes, or after a time without activity, a task expires and its sandbox is deleted.",
      when: "When tasks expire too soon or linger.",
      keywords: ["expire", "expiry", "cleanup", "inactive", "retention"],
      cli: ["bree tasks settings", "bree tasks settings set"],
      api: ["GET /api/v0/task-settings", "PATCH /api/v0/task-settings"]
    },
    %{
      id: "activity",
      section: :people,
      title: "Activity feed",
      what:
        "Watch the organization's activity live: messages, runs and tool calls, tasks, builds, git decisions, sandboxes, network and extensions.",
      when: "To see what Bree is doing, or debug something that happened.",
      keywords: ["activity", "audit", "feed", "watch", "debug", "logs"],
      cli: ["bree activity"],
      api: ["GET /api/v0/activity"]
    },
    %{
      id: "extension-hosting",
      section: :extensions,
      title: "Extensions repository",
      what: "Name the repository Bree deploys extensions from, or stop deploying from it.",
      when: "Before the organization's first extension can run.",
      keywords: ["extensions repository", "deploy", "hosting", "install extension"],
      cli: ["bree extensions hosting set <repository>", "bree extensions hosting off"],
      api: ["PUT /api/v0/extension-hosting", "DELETE /api/v0/extension-hosting"]
    },
    %{
      id: "extension-admin",
      section: :extensions,
      title: "Approve and manage extensions",
      what:
        "Approve or decline an extension version's permissions, pause or resume an extension, retry or skip a parked workflow instance, register one by hand.",
      when: "When an extension version waits for approval, or a workflow instance is parked.",
      keywords: ["approve", "decline", "pause", "resume", "unpark", "parked", "permissions"],
      cli: [
        "bree extensions approve <version-id>",
        "bree extensions decline <version-id>",
        "bree extensions pause <name>",
        "bree extensions resume <name>",
        "bree extensions unpark <workflow-instance-id>",
        "bree extensions register <url>"
      ],
      api: [
        "POST /api/v0/extensions",
        "POST /api/v0/extensions/:name/pause",
        "POST /api/v0/extensions/:name/resume",
        "POST /api/v0/extension-versions/:id/approve",
        "POST /api/v0/extension-versions/:id/decline",
        "POST /api/v0/workflow-instances/:id/unpark"
      ]
    },
    %{
      id: "extension-retention",
      section: :extensions,
      title: "Extension limits and retention",
      what:
        "How long idle workflow instances are kept, each extension's ceilings on workflow instances and state, and pruning idle ones now.",
      when: "When an extension nears its limits, or its old workflow instances should go.",
      keywords: ["retention", "limits", "prune", "expire", "idle", "state size", "cleanup"],
      cli: [
        "bree extensions settings",
        "bree extensions limits <name>",
        "bree extensions prune <name>"
      ],
      api: [
        "GET /api/v0/extension-settings",
        "PATCH /api/v0/extension-settings",
        "PATCH /api/v0/extensions/:name/limits",
        "POST /api/v0/extensions/:name/prune"
      ]
    },
    %{
      id: "network-rules",
      section: :network,
      title: "Network rules and ceilings",
      what:
        "The organization's baseline rules (hosts each kind of agent may reach), presets, and the ceilings on what environments may request and members may approve.",
      when: "When agents need a host every time, not just for one task.",
      keywords: ["internet", "hosts", "allowlist", "baseline", "ceiling", "preset", "firewall"],
      cli: ["bree network show", "bree network rules add", "bree network ceiling add"],
      api: [
        "GET /api/v0/network",
        "PATCH /api/v0/network",
        "POST /api/v0/network/rules",
        "DELETE /api/v0/network/rules/:id"
      ]
    },
    %{
      id: "network-requests-enable",
      section: :network,
      title: "Let agents ask for network access",
      what:
        "Let agents of chosen kinds, in chosen repositories, ask a person for hosts with request_network_access.",
      when: "When agents keep hitting closed hosts and people should decide case by case.",
      keywords: ["internet", "allow", "ask", "network requests", "enable"],
      cli: ["bree network requests enable --kind <front|task|run>"],
      api: ["PATCH /api/v0/network"]
    },
    %{
      id: "mcp-servers",
      section: :tools,
      title: "MCP servers",
      what:
        "Register the organization's hosted MCP servers (streamable HTTP) so agents get their tools as <server>__<tool>: with no authentication, an organization secret, or each person's own OAuth authorization; for chosen kinds of agent.",
      when:
        "When a team wants agents to use an issue tracker, error monitoring or an internal service over MCP.",
      keywords: [
        "mcp",
        "mcp server",
        "integration",
        "tools",
        "oauth",
        "linear",
        "sentry",
        "connector"
      ],
      cli: [
        "bree mcp list",
        "bree mcp add",
        "bree mcp show",
        "bree mcp update",
        "bree mcp remove",
        "bree mcp refresh"
      ],
      api: [
        "GET /api/v0/mcp-servers",
        "POST /api/v0/mcp-servers",
        "GET /api/v0/mcp-servers/:name",
        "PATCH /api/v0/mcp-servers/:name",
        "DELETE /api/v0/mcp-servers/:name",
        "POST /api/v0/mcp-servers/:name/refresh"
      ]
    },
    %{
      id: "mcp-link",
      section: :tools,
      title: "Link your account at an MCP server",
      what:
        "Authorize Bree to use an MCP server as you, for servers that act as each person, so agents working for you can call its tools.",
      when: "When an agent says a server acts as you and you haven't linked your account there.",
      keywords: ["mcp", "link", "authorize", "oauth", "not linked"],
      cli: ["bree mcp link <server>", "bree mcp unlink <server>"],
      api: [
        "GET /api/v0/mcp-servers/:name/authorization",
        "DELETE /api/v0/mcp-servers/:name/authorization"
      ]
    },
    %{
      id: "tool-policy",
      section: :tools,
      title: "Tool policy",
      what:
        "Which tool calls the organization allows, for Bree's tools and MCP servers' alike: a switch (all, none, listed), per-server switches, and rules that allow, deny or ask by agent kind, repository, environment, role, extension and surface.",
      when:
        "When a tool should never run, should run only in some places, or should wait for a person first.",
      keywords: ["tool policy", "allow", "deny", "ask", "restrict tools", "mcp"],
      cli: [
        "bree tools policy show",
        "bree tools policy set",
        "bree tools policy server",
        "bree tools policy add",
        "bree tools policy remove",
        "bree tools policy check"
      ],
      api: [
        "PATCH /api/v0/tool-policy",
        "PATCH /api/v0/tool-policy/servers/:name",
        "POST /api/v0/tool-policy/rules",
        "DELETE /api/v0/tool-policy/rules/:id",
        "POST /api/v0/tool-policy/check"
      ]
    },
    %{
      id: "approvals",
      section: :tools,
      title: "Approvals",
      what:
        "What's waiting for a person: tool calls a rule asks about, agents' network requests and extension versions. List them by task or conversation, approve (once or for the session, for this task or the baseline) or decline.",
      when: "When an agent's call or request waits for someone, or to see what a task waits on.",
      keywords: ["approve", "approval", "decline", "pending", "waiting", "ask"],
      cli: [
        "bree approvals list",
        "bree approvals show",
        "bree approvals approve",
        "bree approvals decline"
      ],
      api: [
        "GET /api/v0/approvals",
        "GET /api/v0/approvals/:id",
        "POST /api/v0/approvals/:id/approve",
        "POST /api/v0/approvals/:id/decline"
      ]
    },
    %{
      id: "apps",
      section: :tools,
      title: "Connected apps",
      what:
        "Connect an application so it can vouch for its own people in conversations Bree keeps for it: register its public keys and MCP server, list the tools an organization lets it use, and disable it.",
      when: "When a company wants Bree inside its own product, or to see what an app may do.",
      keywords: ["app", "connected app", "embed", "jwks", "product", "vouch"],
      cli: [
        "bree apps list",
        "bree apps show",
        "bree apps add",
        "bree apps update",
        "bree apps access set",
        "bree apps access off",
        "bree apps disable",
        "bree apps enable"
      ],
      api: [
        "GET /api/v0/apps",
        "POST /api/v0/apps",
        "GET /api/v0/apps/:name",
        "PATCH /api/v0/apps/:name",
        "PUT /api/v0/apps/:name/access",
        "DELETE /api/v0/apps/:name/access",
        "POST /api/v0/apps/:name/disable",
        "POST /api/v0/apps/:name/enable"
      ]
    },
    %{
      id: "profiles",
      section: :people,
      title: "Agent profiles",
      what:
        "Say what a front agent is for: publish a profile's versions, activate one, add to an app's profile, and set the organization's default or a Slack channel's.",
      when: "When an agent should work differently, or for a team that doesn't write code.",
      keywords: ["profile", "persona", "instructions", "role", "front agent"],
      cli: [
        "bree profiles list",
        "bree profiles show",
        "bree profiles push",
        "bree profiles activate",
        "bree profiles withdraw",
        "bree profiles try",
        "bree profiles addition",
        "bree profiles default",
        "bree profiles channel"
      ],
      api: [
        "GET /api/v0/profiles",
        "GET /api/v0/profiles/:name",
        "POST /api/v0/profiles/:name/versions",
        "POST /api/v0/profiles/:name/versions/:number/activate",
        "POST /api/v0/profiles/:name/versions/:number/withdraw",
        "POST /api/v0/profiles/:name/trials",
        "GET /api/v0/profiles/:name/trials/:id",
        "PUT /api/v0/profiles/:name/addition",
        "PUT /api/v0/profiles/default",
        "PUT /api/v0/slack/channels/:id/profile"
      ]
    },
    %{
      id: "app-backends",
      section: :tools,
      title: "A connected app's own API",
      what:
        "What a connected app's backend calls: exchange a signed assertion for a short-lived token, then read, send to and follow that one conversation, decide what it asks that person, and get a link that joins the person to their Bree account.",
      when: "When building a connected app's side of the integration.",
      keywords: ["assertion", "token exchange", "app token", "link account"],
      api: [
        "POST /api/v0/apps/token",
        "GET /api/v0/app/conversation",
        "POST /api/v0/app/conversation/messages",
        "GET /api/v0/app/conversation/events",
        "POST /api/v0/app/link",
        "GET /api/v0/app/approvals",
        "POST /api/v0/app/approvals/:id/approve",
        "POST /api/v0/app/approvals/:id/decline"
      ]
    }
  ]

  @doc "The entries, as `Bree.Catalog.Entry` structs."
  def entries,
    do: for(e <- @entries, do: struct!(Entry, Map.merge(e, %{type: :capability, agents: []})))
end
