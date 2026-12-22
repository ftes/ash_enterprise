defmodule Battery.Platform.SystemActor do
  @moduledoc "The battery's system actors (`ash_platform`)."

  use AshPlatform.SystemActor,
    actors: [
      oban: "The job runner: the one actor a machinery-only action admits.",
      seed: "Seeding.",
      ai: "An attribution label with no authority."
    ],
    machinery: :oban,
    unprivileged: [:ai]
end
