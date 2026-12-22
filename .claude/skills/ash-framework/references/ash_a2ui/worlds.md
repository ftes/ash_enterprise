# Worlds: the same surface over records that are not live

A world is a set of records beside the live ones: a simulation's, a plan's, a
rehearsal's. `?world=<ref>` names the one a page shows. The host says what a
reference means; the library makes sure that every read of the page is of that
world, that every action taken there says so, and that a reader can tell.

## The provider

- A host has one, an `AshA2ui.World.Provider`, set with `config :ash_a2ui,
  :world_provider, MyApp.Worlds`. Without one no world can be opened: a page with
  `worlds: true` refuses every `?world=`, and any other ignores it.
- `prepare_query/2` gets every resource that is read. Give one that has no rows
  of the world `Ash.Query.filter(query, false)`. Never return the query as it
  came for a resource you did not think of: that shows its live rows.
- `action_context/2` returns what every action there carries in its `context`,
  with at least one key. The action must look at it: the library cannot stop an
  action that writes to the live records. Raise for an action that is not made
  for worlds, and it is refused.
- A calculation, an aggregate or a filter that the *resource* declares is not
  prepared apart, nor are the join rows of a `many_to_many`. Give the resource what
  it needs through the `context:` of `read_options/2`, or do not show the field.
- A world that is a tenant, or that is read at an instant, says so in
  `read_options/2` (`:tenant`, `:as_of`), never on the query: that is refused.
  Actions run in that tenant. They run now, not at that instant.
- Raise in `prepare_query/2` when the world has ended. An empty page would be
  taken for an empty plan.
- `parse/1` and `label/1` are not told who asks. Put nothing in a label or a
  reason that only some people may know. Policies apply in a world as anywhere.

## What fails is refused

- A reference that is unknown, malformed or refused, and a provider that raises
  or answers with the wrong thing, give a surface that says so and has no
  records. An action there is answered with `WORLD_REFUSED` and does not run.
- Do not work around it by opening the live surface instead: a page that shows
  live rows under the address of a plan is the mistake this is here to prevent.

## Reading and acting

- `use AshA2ui.LiveRenderer, worlds: true` reads `?world=`, rebuilds the page
  when it changes and assigns `:ash_a2ui_world`. Give it to every page a world
  is linked to: a page without it shows no records under the address of a world,
  and a button to the live ones.
- The other pages of the application ignore `?world=` and would show live records
  under it. Put `plug AshA2ui.World.Plug, html: {MyAppWeb.WorldRefused, :page}` last
  in the browser pipeline and `on_mount AshA2ui.World.Plug` on each `live_session`:
  both, as the hook sends the browser to the plug. `page` is a function component
  without records; `@address` is the way to the live ones.
- `page_fn`, `inputs_fn`, `on_form_submit`, `on_document_submit`, `open_surface`, the
  `context` of an extra surface and your own callbacks get the socket. Those that
  read, show or write records must look at `ash_a2ui_world`.
- Elsewhere pass `world: AshA2ui.World.open(ref)` to
  `AshA2ui.Info.build_surface/2`, `build_data_model/2` and
  `AshA2ui.ActionHandler.handle/3`, all three, as `as_of:`, and to their like in
  `AshA2ui.Dynamic`. A bare reference raises.
- A `surface_fn`, `data_model_fn` or `action_fn` of your own must pass
  `opts[:world]` on.
- `AshA2ui.World.put_param/2` sets or removes `world` on a path and keeps the
  rest.

## Code of the host that the library calls

- The source of a `:tape`, `:receipt`, `:log_tail`, `:tree`, `:diff`, `:graph`, `diagram`,
  `editable_document` or `counts_source`, and the module of an `action`'s `via`,
  could read or write the live records. In a world one is only called when it is
  an `AshA2ui.World.Source`, whose `worlds?/0` returns `true`.
- It then has the provider's own term as `opts[:world]` (a diagram, a document
  and a `via` function: `context.world`), and must answer only with what is of
  it. `tenant` and `as_of` are those the world is read with. A `via` function also has `context.action_context`, for the action it
  runs. Two worlds do not share a `topic/2`.
- One that is not is never asked: its part says that it could not be read, and
  its action is refused.

## A live baseline

- `world :live` on a `component`, or on a `column` of a `layout`, reads the live
  records in every world, and says so over the component in one that is not live.
- It shows and does not act. A form, and a component with row, bulk, create or
  update actions, `editable`, `lead` or a field with a `field_action`, does not
  take it.

## Making a world

- `action :fork_world` on a surface offers its resource's generic action of that
  name: a public `argument :from, :string`, returning the `:string` reference of
  the new world. The compiler says so when it does not fit.
- `from` is the world shown, set by the server, `nil` for the live one. Do not add
  a field for it. `allow_nil? false` on it: no button on the live records.
- The actor needs the right to run it. The button is drawn either way, and a
  refusal is said.
- There is no button that makes a world's records live. That is an action of the
  host on the live records, on a page that shows them.

## What is not of a world

`AshA2ui.Shell.Search`, the references of a canvas document, the `render_a2ui`
action, a LiveView nested in the page, and a page that a reference link opens read
the live records. Say so where you offer them.
