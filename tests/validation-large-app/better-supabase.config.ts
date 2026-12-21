import { defineConfig } from "better-supabase/config";

import { largeAppProvider } from "./src/provider.ts";

// The module config the app adopts better-supabase with: every module runs
// on its existing tables (found in 000_large_app.sql) and its names, and the permissions are
// the app's authorization provider's, read from a frozen snapshot of its
// output (authorization-provider.json). Only support sessions, the realtime
// registry and the blocks the app had no tables for are new. The app keeps
// its tables in `public`; the fixture puts them in `large_app`.
export default defineConfig({
  // add finds the app's own tables in these schemas.
  database: {
    schemas: ["public", "large_app"],
    // can_subject calls the row template as authenticated; the _for form stays
    // with the service role and definer callers.
    expose: {
      "large_app.authz_file_node_rows(text, text[])": {
        execute: ["authenticated"],
      },
    },
  },
  auth: { authorization: largeAppProvider() },
  // The app's file tree is a comment subject whose read, comment and update
  // are granted per row through the provider's rowsWith template.
  recordTypes: {
    file_node: {
      idType: "uuid",
      permissions: {
        comment: { key: "fileNode.comment", rows: "file_node" },
        moderate: { key: "fileNode.update", rows: "file_node" },
        read: { key: "fileNode.read", rows: "file_node" },
      },
      table: "large_app.file_node",
    },
  },
  // The record types comments attach to are @bsb subject tags in 000_large_app.sql.
  blocks: [
    // Tenant defaults that new organizations receive.
    { block: "seeds" },
    {
      block: "permissions",
      model: "provider",
      activeTenant: {
        profileColumn: "large_app.profiles.active_organization_id",
        key: "user_id",
      },
    },
    {
      block: "memberships",
      tables: { memberships: "large_app.organization_users" },
      columns: { memberships: { role: "role_id" } },
      options: {
        // The roles table holds the system roles too.
        roleThrough: {
          table: "large_app.roles",
          id: "id",
          column: "key",
          where: "{row}.scope = 'organization'",
        },
        sameTenant: [
          {
            table: "large_app.tasks",
            column: "project_id",
            references: "large_app.projects",
          },
          {
            table: "large_app.customer_contacts",
            column: "customer_id",
            references: "large_app.customers",
          },
          // A task's contact works at the task's customer.
          {
            table: "large_app.tasks",
            column: "contact_id",
            references: "large_app.customer_contacts",
            match: { customer_id: "customer_id" },
          },
          // A task's customer is its project's customer.
          {
            table: "large_app.tasks",
            column: "customer_id",
            references: "large_app.customers",
            match: { "project_id.customer_id": "id" },
            through: { project_id: "large_app.projects" },
          },
          // Task labels are the organization's tags of kind task.
          {
            table: "large_app.tasks",
            column: "label_id",
            references: {
              table: "large_app.organization_tags",
              tenant: "tenant_id",
              where: "{row}.kind = 'task'",
            },
          },
          {
            table: "large_app.file_node_grant",
            column: "team_id",
            references: { table: "large_app.teams", tenant: "tenant_id" },
          },
          {
            table: "large_app.employees",
            column: "department_team_id",
            references: { table: "large_app.teams", tenant: "tenant_id" },
          },
          {
            table: "large_app.webhook_deliveries",
            column: "destination_id",
            references: "large_app.webhook_destinations",
          },
        ],
      },
    },
    {
      block: "organizations",
      tables: { organizations: "large_app.organizations" },
      callbacks: {
        schema: "large_app",
        functions: { after_organization_create: "seed_organization" },
      },
      // The app has no `members.read`; every role holds `people.read`.
      permissions: { listMembers: "people.read" },
      options: {
        attributes: ["website", "logo_path", "default_currency"],
        reservedSlugs: ["app", "admin"],
        // Deleting an organization runs the data-lifecycle purge.
        deleteMode: "lifecycle",
      },
    },
    {
      block: "invitations",
      tables: {
        invitations: "large_app.organization_invitations",
        platformInvitations: "large_app.organization_invitations",
      },
      columns: {
        invitations: {
          tenant: "organization_id",
          role: "role_id",
          tokenHash: "token",
        },
      },
      options: {
        tokenStorage: "plain",
        platformRoles: {
          table: "large_app.user_roles",
          user: "user_id",
          role: "role_id",
          through: {
            table: "large_app.roles",
            id: "id",
            column: "key",
            where: "{row}.scope = 'system'",
          },
        },
      },
    },
    {
      block: "profiles",
      tables: { profiles: "large_app.profiles" },
      columns: { profiles: { key: "user_id", avatar: "avatar_path" } },
      callbacks: {
        schema: "large_app",
        functions: { after_profile_sync: "create_contact_profile" },
      },
      options: {
        syncTrigger: false,
        usernameMaxLength: 30,
        metadata: { first_name: "first_name", last_name: "last_name" },
      },
    },
    {
      block: "impersonation",
      permissions: {
        start: "platform.users.manage",
        read: "platform.users.manage",
      },
      // The app's support staff start sessions alone; it has no second approver.
      options: { approval: "none" },
    },
    {
      block: "audit",
      tables: {
        log: "large_app.audit_logs",
        restricted: "large_app.audit_log_restricted_details",
      },
      columns: {
        log: {
          record: "target_id",
          tenant: "organization_id",
          metadata: "safe_metadata",
        },
        restricted: {
          entry: "event_id",
          old: null,
          new: null,
          metadata: "restricted_metadata",
        },
      },
      permissions: { read: "audit.view", readAll: "platform.users.manage" },
      options: {
        eventSource: "saas",
        eventCategory: "data",
        readPolicy: true,
        // The app's category check names the shared categories its own way.
        values: {
          category: {
            membership: "users",
            access: "permissions",
            configuration: "settings",
            integration: "integrations",
            ai: "system",
          },
        },
      },
    },
    {
      block: "outbox",
      tables: { events: "large_app.workflow_events" },
      columns: {
        events: {
          type: "kind",
          tenant: "organization_id",
          key: "idempotency_key",
        },
      },
      idType: "uuid",
      options: { defaultSource: "domain", blockSource: "domain" },
    },
    {
      block: "notifications",
      schema: "better_supabase",
      tables: {
        events: "large_app.notification_events",
        recipients: "large_app.notification_recipients",
        deliveries: "large_app.notification_deliveries",
        subscriptions: "large_app.notification_subscriptions",
        preferences: "large_app.notification_preferences",
      },
      columns: {
        events: {
          tenant: "organization_id",
          actor: "actor_user_id",
          data: "metadata",
        },
        recipients: { tenant: "organization_id", user: "recipient_user_id" },
        deliveries: { tenant: "organization_id" },
        subscriptions: { tenant: "organization_id" },
        preferences: { tenant: "organization_id" },
      },
      idType: "uuid",
      options: {
        topic: "organization:{tenantId}:notifications:{userId}",
        channels: ["in_app", "email"],
      },
    },
    {
      block: "webhooks",
      tables: {
        endpoints: "large_app.webhook_destinations",
        secrets: "large_app.webhook_destination_secrets",
        deliveries: "large_app.webhook_deliveries",
      },
      columns: {
        endpoints: { tenant: "organization_id", eventTypes: "event_kinds" },
        secrets: { tenant: "organization_id", endpoint: "destination_id" },
        deliveries: {
          tenant: "organization_id",
          endpoint: "destination_id",
          type: "event_kind",
          run: "workflow_run_id",
          leasedUntil: "leased_until",
        },
      },
      permissions: { manage: "webhook.manage", read: "webhook.view" },
      options: {
        secretStorage: "column",
        eventIdType: "uuid",
        runIdType: "uuid",
        defaultFormat: "cloudevents",
        statuses: {
          delivering: "processing",
          succeeded: "completed",
          retrying: "failed",
          dead: "dead_lettered",
        },
      },
    },
    {
      block: "credentials",
      tables: { secrets: "large_app.integration_credentials" },
      columns: {
        secrets: {
          name: "key",
          tenant: "organization_id",
          vaultId: "vault_secret_id",
        },
      },
    },
    {
      block: "incoming-webhooks",
      tables: { endpoints: "large_app.inbound_webhooks" },
      columns: {
        endpoints: {
          tenant: "organization_id",
          tokenHash: "token_digest",
          verify: "verification",
          secretId: "vault_secret_id",
          metadata: "settings",
        },
      },
      permissions: {
        create: "webhook.manage",
        update: "webhook.manage",
        delete: "webhook.manage",
        read: "webhook.view",
      },
    },
    {
      block: "webhook-inbox",
      tables: { messages: "large_app.inbound_webhook_events" },
      columns: {
        messages: {
          messageId: "external_id",
          eventType: "event_kind",
          tenant: "organization_id",
          lockedUntil: "locked_until",
        },
      },
    },
    {
      block: "numbering",
      tables: { sequences: "large_app.organization_number_sequences" },
    },
    {
      block: "teams",
      tables: { teams: "large_app.teams", members: "large_app.team_members" },
    },
    {
      block: "tags",
      tables: { tags: "large_app.organization_tags", taggings: null },
      // The app's provider has no apply permission; tagging needs manage.
      permissions: { apply: "tags.manage" },
      on: {
        task: {
          kinds: ["task"],
          links: {
            table: "large_app.task_tags",
            subject: "task_id",
            tag: "tag_id",
          },
        },
      },
    },
    {
      block: "state-machine",
      tables: { history: "large_app.status_history" },
      columns: { history: { actor: "actor_user_id" } },
    },
    {
      block: "custom-fields",
      tables: {
        definitions: "large_app.field_definitions",
        options: "large_app.field_options",
        values: "large_app.field_values",
      },
      options: {
        valueWrite: {
          customer: "custom_fields.manage",
          file_node: "custom_fields.manage",
          project: "custom_fields.manage",
          task: "tasks.write",
        },
      },
    },
    {
      block: "share-links",
      tables: {
        links: "large_app.share_links",
        views: "large_app.subject_views",
        state: "large_app.subject_user_state",
      },
    },
    {
      block: "reminders",
      tables: {
        rules: "large_app.recurrence_rules",
        reminders: "large_app.reminders",
        deliveries: "large_app.reminder_deliveries",
      },
    },
    { block: "imports", tables: { runs: "large_app.import_runs" } },
    // The app keeps no attachment rows, sort keys, soft deletes, drives,
    // mirrors, legal holds, locks, download blocks or previews on its tree, so
    // the drive adopts the tree and grants and leaves uploads to it.
    {
      block: "drive",
      tables: {
        nodes: "large_app.file_node",
        grants: "large_app.file_node_grant",
      },
      columns: {
        nodes: { tenant: "organization_id" },
        grants: { tenant: "organization_id", node: "file_node_id" },
      },
      options: { roles: ["viewer", "commenter", "editor"] },
    },
    "realtime-tables",
    // The app's provider lists no subjects key, so record teams use its
    // people.manage.
    { block: "subjects", permissions: { manage: "people.manage" } },
    // Comments are messages on the messaging core; the app's provider names
    // its comment permissions, so messaging checks those keys.
    {
      block: "messaging",
      permissions: {
        read: "comments.read",
        send: "comments.create",
        moderate: "comments.moderate",
      },
    },
    {
      block: "comments",
      permissions: {
        read: "comments.read",
        create: "comments.create",
        moderate: "comments.moderate",
      },
    },
    {
      block: "attachments",
      on: {
        task: { idType: "uuid", cascade: true },
        project: { idType: "uuid", scope: "project" },
        // large_app.customers checks crm.read, not tenant membership (BS345).
        customer: {
          idType: "bigint",
          permissions: { read: "crm.read", upload: "crm.read" },
        },
      },
    },
    {
      block: "data-lifecycle",
      options: {
        autoTables: {
          schemas: ["large_app"],
          user: "created_by",
          exclude: [
            "large_app.audit_*",
            "large_app.roles",
            "large_app.user_roles",
          ],
        },
        // Exports leave out token, secret and hash columns of the auto tables.
        omitPattern: true,
        anonymize: [
          {
            table: "large_app.employees",
            after: "365 days",
            from: "archived_at",
            set: {
              first_name: "Anonymized",
              last_name: null,
              work_email: null,
              job_title: null,
            },
            markedBy: "anonymized_at",
          },
        ],
      },
    },
    { block: "api-keys", options: { scopes: "catalog" } },
    {
      block: "sessions",
      options: { policies: true, exclude: ["large_app.roles"] },
    },
    "jsonb-schemas",
    {
      block: "settings",
      options: {
        schemas: {
          user: {
            theme: { type: "string", enum: ["light", "dark", "system"] },
          },
          organization: {
            fiscal_year_start: { type: "integer", minimum: 1, maximum: 12 },
            default_currency: { type: "string", pattern: "^[A-Z]{3}$" },
          },
        },
      },
    },
  ],
});
