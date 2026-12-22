defmodule AshEnterprise.Test.DailyFixtures do
  @moduledoc """
  SYNTHETIC data for the daily-loop surface tests (Today, Calendar, Inbox,
  Slack, People, Approvals, Accounts, Erasure): a seeded tenant whose admin
  carries their `ActorContext`, calendar events relative to now, a morning
  brief parked on its BPMN approval task, conversations and linked accounts.
  Every person is on `example.test`; nothing here is real.
  """

  require Ash.Query

  alias AshEnterprise.Accounts.User
  alias AshEnterprise.Agents.MorningBrief
  alias AshEnterprise.Bpmn.Definition

  alias AshEnterprise.Canonical.{
    CalendarEvent,
    Conversation,
    ConversationParticipant,
    EventAttendee,
    Message,
    Person
  }

  alias AshEnterprise.Platform.{Seeder, StarterRoles, SystemActor}
  alias AshEnterprise.Security
  alias AshEnterprise.Security.ActorContext

  @doc "A seeded tenant: `%{actor:, user:, tenant:, organization:}`. `operator?: true` grants the Platform Operator role; `builder?: true` the Builder recipe; `organization_id:` picks its id."
  def tenant!(opts \\ []) do
    n = System.unique_integer([:positive])
    email = Keyword.get(opts, :email, "daily-#{n}@example.test")

    seeded =
      Seeder.seed_tenant(
        name: "Daily #{n}",
        unique_name: "daily-#{n}",
        email: email,
        organization_id: Keyword.get(opts, :organization_id)
      )

    if Keyword.get(opts, :operator?, false), do: Seeder.grant_platform_operator(seeded.user)

    user =
      if Keyword.get(opts, :builder?, false),
        do: make_builder!(seeded.user, seeded.organization.id, seeded.business_unit),
        else: seeded.user

    %{
      actor: actor(user),
      user: user,
      tenant: seeded.organization.id,
      organization: seeded.organization,
      email: email
    }
  end

  @doc """
  A member of `admin`'s tenant, in its root business unit, holding one role that
  grants exactly `grants` (`{resource, verb, depth}`; `[]` grants nothing):
  `%{actor:, user:, tenant:, email:}`. A resource may be a privilege's name, such as a
  secured column's `"AshEnterprise.Credentialing.Credential#number"`.
  """
  def member!(admin, role_name, grants) do
    actor = SystemActor.seed()
    tenant = admin.tenant
    unit_id = admin.user.owning_business_unit_id

    role =
      Security.Role
      |> Ash.Changeset.for_create(
        :create,
        %{name: role_name, owning_business_unit_id: unit_id},
        actor: actor,
        tenant: tenant
      )
      |> Ash.create!()

    for {resource, verb, depth} <- grants do
      name = if is_binary(resource), do: resource, else: inspect(resource)

      privilege =
        Security.Privilege
        |> Ash.Query.filter(resource_name == ^name and access_right == ^verb)
        |> Ash.read_one!(authorize?: false)

      Security.RolePrivilege
      |> Ash.Changeset.for_create(
        :create,
        %{role_id: role.id, privilege_id: privilege.id, depth: depth},
        actor: actor,
        tenant: tenant
      )
      |> Ash.create!()
    end

    email = "member-#{System.unique_integer([:positive])}@example.test"

    user =
      User
      |> Ash.Changeset.for_create(
        :register_with_password,
        %{email: email, password: "password1234", password_confirmation: "password1234"},
        authorize?: false
      )
      |> Ash.create!()
      |> Ash.Changeset.for_update(:assign_to_business_unit, %{owning_business_unit_id: unit_id},
        authorize?: false
      )
      |> Ash.update!()

    Security.UserRole
    |> Ash.Changeset.for_create(
      :assign,
      %{user_id: user.id, role_id: role.id, scoping_business_unit_id: unit_id},
      actor: actor,
      tenant: tenant
    )
    |> Ash.create!()

    %{actor: actor(user), user: user, tenant: tenant, email: email}
  end

  @doc """
  `count` SYNTHETIC teams in `admin`'s tenant and business unit, named
  `"<prefix> <n>"`, inserted in bulk batches of `batch_size` without returning
  them. Audited like any team create.
  """
  def teams!(admin, count, opts \\ []) do
    prefix = Keyword.get(opts, :prefix, "Team")
    first = Keyword.get(opts, :from, 1)
    unit_id = admin.user.owning_business_unit_id

    %Ash.BulkResult{status: :success} =
      first..(first + count - 1)//1
      |> Stream.map(&%{name: "#{prefix} #{&1}", owning_business_unit_id: unit_id})
      |> Ash.bulk_create!(AshEnterprise.Accounts.Team, :create,
        tenant: admin.tenant,
        actor: SystemActor.seed(),
        authorize?: false,
        batch_size: Keyword.get(opts, :batch_size, 500),
        return_records?: false,
        return_errors?: true,
        stop_on_error?: true
      )

    :ok
  end

  @doc "Deactivates a member's account (offboarding) and returns them with a fresh actor."
  def deactivate!(%{user: user} = member) do
    user =
      user
      |> Ash.Changeset.for_update(:deactivate, %{}, authorize?: false)
      |> Ash.update!()

    %{member | user: user, actor: actor(user)}
  end

  @doc """
  Publishes `morning.brief` as the platform baseline, as a fresh deployment
  runs it: every tenant resolves it with nothing of its own provisioned.
  Call `AshEnterprise.Process.Resolver.forget_platform_tenant/0` on exit.
  """
  def platform_brief_process! do
    AshEnterprise.Process.Resolver.forget_platform_tenant()
    platform = Seeder.seed_platform_organization()
    opts = [actor: SystemActor.process(), tenant: platform.id]

    %{
      key: "morning.brief",
      name: "Morning brief",
      xml: File.read!("priv/bpmn/morning_brief.bpmn")
    }
    |> Definition.create!(opts)
    |> Definition.publish!(opts)
  end

  @doc """
  Gives `user` the seeded Builder role in `tenant`, scoped to `unit` (the tenant's
  root business unit by default). Requires the tenant to have been seeded.
  """
  def make_builder!(user, tenant, unit \\ nil) do
    actor = SystemActor.seed()

    role =
      Security.Role
      |> Ash.Query.filter(name == ^StarterRoles.fetch!(:builder).name)
      |> Ash.read_one!(actor: actor, tenant: tenant)

    unit =
      unit ||
        AshEnterprise.Accounts.BusinessUnit
        |> Ash.Query.filter(is_nil(parent_business_unit_id))
        |> Ash.read_one!(actor: actor, tenant: tenant)

    Security.UserRole
    |> Ash.Changeset.for_create(
      :assign,
      %{user_id: user.id, role_id: role.id, scoping_business_unit_id: unit.id},
      actor: actor,
      tenant: tenant
    )
    |> Ash.create!()

    user
  end

  @doc "A user with their authorization context attached, as a request carries it."
  def actor(user), do: ActorContext.attach(user, ActorContext.build(user))

  @doc "An erasure scope for synthetic content."
  def scope!(ref \\ "test:daily-#{System.unique_integer([:positive])}") do
    AshEnterprise.Erasure.ensure_scope!(:connection, ref, %{}, actor: SystemActor.oban())
  end

  @doc "A person, upserted on email."
  def person!(%{user: user, tenant: tenant}, email, name) do
    Person
    |> Ash.Changeset.for_create(
      :upsert_from_source,
      Map.merge(owner(user), %{email: email, name: name}),
      tenant: tenant,
      authorize?: false
    )
    |> Ash.create!()
  end

  @doc """
  A moment today on the display zone's clock, as UTC: where an event goes that
  a `today` window must hold whatever hour the test runs at. `now + 60 minutes`
  is tomorrow after 23:00.
  """
  def today_at(%Time{} = time) do
    zone = AshEnterprise.Platform.LocalTime.zone()

    AshEnterprise.Platform.LocalTime.today()
    |> DateTime.new!(time, zone, Tz.TimeZoneDatabase)
    |> DateTime.shift_zone!("Etc/UTC", Tz.TimeZoneDatabase)
  end

  @doc """
  A calendar event `minutes_from_now` ahead (or at `opts[:starts_at]`),
  lasting `minutes`. `opts[:as_of]` writes it as of that instant (the event
  is temporal: it is then known from that instant on), for history tests.
  """
  def event!(%{user: user, tenant: tenant} = ctx, title, minutes_from_now, minutes, opts \\ []) do
    starts_at = opts[:starts_at] || DateTime.add(DateTime.utc_now(), minutes_from_now, :minute)

    organizer =
      opts[:organizer] && person!(ctx, elem(opts[:organizer], 0), elem(opts[:organizer], 1))

    CalendarEvent
    |> Ash.Changeset.for_create(
      :upsert_from_source,
      Map.merge(owner(user), %{
        title: title,
        starts_at: starts_at,
        ends_at: DateTime.add(starts_at, minutes, :minute),
        location: opts[:location],
        status: Keyword.get(opts, :status, :confirmed),
        external_system: "test",
        external_id: "evt-#{System.unique_integer([:positive])}",
        organizer_id: organizer && organizer.id,
        erasure_scope_id: (opts[:scope] || scope!()).id
      }),
      [tenant: tenant, authorize?: false] ++ as_of_opt(opts)
    )
    |> Ash.create!()
  end

  @doc """
  `event` re-projected with `changes` (`starts_at`, `ends_at`, `status`,
  `title`, …) through the same upsert a sync writes, as of `opts[:as_of]`
  (default now). A reschedule opens the event's next version.
  """
  def reproject_event!(%{tenant: tenant}, event, changes, opts \\ []) do
    base =
      Map.take(event, [
        :title,
        :starts_at,
        :ends_at,
        :location,
        :status,
        :external_system,
        :external_id,
        :organizer_id,
        :erasure_scope_id,
        :owner_id,
        :owner_type,
        :owning_user_id,
        :owning_business_unit_id
      ])

    CalendarEvent
    |> Ash.Changeset.for_create(
      :upsert_from_source,
      Map.merge(base, Map.new(changes)),
      [tenant: tenant, authorize?: false] ++ as_of_opt(opts)
    )
    |> Ash.create!()
  end

  defp as_of_opt(opts) do
    case opts[:as_of] do
      %DateTime{} = as_of -> [as_of: as_of]
      nil -> []
    end
  end

  @doc "A conversation in `system` (`gmail` or `slack`) with one inbound message."
  def conversation!(%{user: user, tenant: tenant} = ctx, system, subject, body) do
    scope = scope!()
    sender = person!(ctx, "sender-#{System.unique_integer([:positive])}@example.test", "Sender")

    conversation =
      Conversation
      |> Ash.Changeset.for_create(
        :upsert_from_source,
        Map.merge(owner(user), %{
          subject: subject,
          participants: %{},
          external_system: system,
          external_id: "conv-#{System.unique_integer([:positive])}",
          erasure_scope_id: scope.id
        }),
        tenant: tenant,
        authorize?: false
      )
      |> Ash.create!()

    Message
    |> Ash.Changeset.for_create(
      :upsert_from_source,
      Map.merge(owner(user), %{
        body: body,
        sent_at: DateTime.utc_now(),
        direction: :inbound,
        external_system: system,
        external_id: "msg-#{System.unique_integer([:positive])}",
        conversation_id: conversation.id,
        sender_id: sender.id,
        erasure_scope_id: scope.id
      }),
      tenant: tenant,
      authorize?: false
    )
    |> Ash.create!()

    conversation
  end

  @doc """
  A conversation in `system` with `people` taking part and `messages`, oldest first,
  each `{direction, sender, body, minutes_ago}` (`sender` a person; for `:outbound`,
  the person themself). `opts[:kind]` sets a Slack conversation's kind.
  """
  def thread!(%{user: user, tenant: tenant}, system, subject, people, messages, opts \\ []) do
    scope = scope!()
    system_opts = [tenant: tenant, authorize?: false]

    conversation =
      Conversation
      |> Ash.Changeset.for_create(
        :upsert_from_source,
        Map.merge(owner(user), %{
          subject: subject,
          participants: %{},
          kind: opts[:kind],
          external_system: system,
          external_id: "conv-#{System.unique_integer([:positive])}",
          erasure_scope_id: scope.id
        }),
        system_opts
      )
      |> Ash.create!()

    for person <- people do
      ConversationParticipant
      |> Ash.Changeset.for_create(
        :derive,
        Map.merge(owner(user), %{conversation_id: conversation.id, person_id: person.id}),
        system_opts
      )
      |> Ash.create!()
    end

    for {direction, sender, body, minutes_ago} <- messages do
      Message
      |> Ash.Changeset.for_create(
        :upsert_from_source,
        Map.merge(owner(user), %{
          body: body,
          sent_at: DateTime.add(DateTime.utc_now(), -minutes_ago, :minute),
          direction: direction,
          external_system: system,
          external_id: "msg-#{System.unique_integer([:positive])}",
          conversation_id: conversation.id,
          sender_id: sender.id,
          erasure_scope_id: scope.id
        }),
        system_opts
      )
      |> Ash.create!()
    end

    conversation
  end

  @doc "`person` attends `event`, as its projection records an attendee."
  def attendee!(%{user: user, tenant: tenant}, event, person, status \\ :accepted) do
    EventAttendee
    |> Ash.Changeset.for_create(
      :derive,
      Map.merge(owner(user), %{event_id: event.id, person_id: person.id, response_status: status}),
      tenant: tenant,
      authorize?: false
    )
    |> Ash.create!()
  end

  @doc "A moment tomorrow on the display zone's clock, as UTC."
  def tomorrow_at(%Time{} = time) do
    zone = AshEnterprise.Platform.LocalTime.zone()

    AshEnterprise.Platform.LocalTime.today()
    |> Date.add(1)
    |> DateTime.new!(time, zone, Tz.TimeZoneDatabase)
    |> DateTime.shift_zone!("Etc/UTC", Tz.TimeZoneDatabase)
  end

  @doc "Publishes `morning.brief` and starts today's brief: it parks on its approval task."
  def brief!(%{actor: actor, tenant: tenant}) do
    xml = File.read!("priv/bpmn/morning_brief.bpmn")

    unless Definition
           |> Ash.Query.filter(key == "morning.brief" and status == :published)
           |> Ash.exists?(authorize?: false, tenant: tenant) do
      Definition.create!(%{key: "morning.brief", name: "Morning brief", xml: xml},
        actor: SystemActor.process(),
        tenant: tenant
      )
      |> Definition.publish!(actor: SystemActor.process(), tenant: tenant)
    end

    brief =
      MorningBrief
      |> Ash.Changeset.for_create(
        :start_for_date,
        %{brief_date: AshEnterprise.Platform.LocalTime.today()},
        actor: actor,
        tenant: tenant
      )
      |> Ash.create!()

    AshBpmn.start_instance!(AshEnterprise.Bpmn,
      execution_context: :live,
      process: "morning.brief",
      subject: brief,
      actor: actor,
      tenant: tenant
    )

    brief
  end

  @doc "Reloads a brief, unauthorized (assertions only)."
  def reload_brief!(%{id: id}, tenant) do
    MorningBrief
    |> Ash.Query.filter(id == ^id)
    |> Ash.read_one!(authorize?: false, tenant: tenant)
  end

  @doc "A linked account for `key`, owned by the context's user."
  def linked_account!(%{actor: actor, tenant: tenant}, key, label \\ "work") do
    AshEnterprise.Integration.LinkedAccount.link!(
      %{
        provider_config_key: key,
        connection_id: "synthetic-#{key}-#{System.unique_integer([:positive])}",
        label: label
      },
      actor: actor,
      tenant: tenant
    )
  end

  defp owner(user) do
    %{
      owner_id: user.id,
      owner_type: :user,
      owning_user_id: user.id,
      owning_business_unit_id: user.owning_business_unit_id
    }
  end
end
