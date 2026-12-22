defmodule AshEnterprise.SystemOne.LawProposal do
  @moduledoc """
  A proposed law detector, drafted by the law-detector Space from the
  recorded corpus — and nothing live until a person confirms it
  (ADR 0096, ADR 0079; the synthesis plan's S3).

  The mechanism mirrors `QuestionProposal` and `DmnTableProposal`:

  * **Propose** is machinery. It files the detector — kind, tier, the
    regex source and path globs — with its lineage (seed, stats, scores),
    a digest of the corpus it was mined from, and the held-out measure
    that informs the person. The pattern must compile at propose time; an
    artifact that does not compile is refused, never remembered broken.
  * **Confirm** is a person's act (the person check and a grant, no
    system actor, agent or engine). Nothing registers on confirmation:
    the confirmed detector exists as data here, and `to_dsl/2` renders it
    as the exact `AshAgentTools.Laws.Source` snippet and the one-line
    `config :ash_agent_tools, extra_laws:` entry. The person lands them in
    source and commits — governance by construction. Because project laws
    compile into the judge, the adopting PR's own `iron-laws.sh` run plus
    a `Quality.Suite` version are the gated-release evidence (ADR 0058);
    this resource remembers the decision, it does not gate the release.
  * **Reject** declines; the detector scores nothing and the corpus stays.

  Everything here is structural — a pattern, digests, counts, scores — no
  record's values and no person's prose.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.SystemOne,
    ownership: :none,
    lifecycle?: false,
    archival?: false,
    policies?: false

  postgres do
    table "system_one_law_proposals"
    repo AshEnterprise.Repo
  end

  greenmask do
    keep(:detector, because: "the proposed detector spec itself; no record values")
    keep(:search_stats, because: "search counts and stop reason; no record values")
    keep(:scores, because: "error and per-line scores; no record values")
    keep(:held_out, because: "held-out precision and counts; no record values")
  end

  attributes do
    uuid_primary_key :id

    attribute :status, :atom do
      allow_nil? false
      public? true
      default :proposed
      constraints one_of: [:proposed, :confirmed, :rejected]
      description "The ADR 0079 lifecycle: proposed until a person confirms or rejects."
    end

    attribute :law_id, :string do
      allow_nil? false
      public? true
      description "The law id the detector is proposed for."
    end

    attribute :detector, :map do
      allow_nil? false
      public? true

      description "The proposed detector spec: kind, tier, the regex source, path globs."
    end

    attribute :detector_digest, :string do
      allow_nil? false
      public? true
      writable? false

      description "The Space's canonical key for the detector: what was reviewed is what would land."
    end

    attribute :corpus_digest, :string do
      allow_nil? false
      public? true
      description "Digest over the corpus files the search mined from (Gate 0 split identity)."
    end

    attribute :held_out, :map do
      allow_nil? false
      public? true
      default %{}

      description "The held-out measure: precision, false hits, false misses, n. What informs the person."
    end

    attribute :proposer, :string do
      allow_nil? false
      public? true
      description "The learner that drafted the detector and its version."
    end

    attribute :search_seed, :integer do
      allow_nil? false
      public? true
      description "The deterministic seed of the search that produced the winner."
    end

    attribute :search_stats, :map do
      allow_nil? false
      public? true
      default %{}

      description "The search's honest outcome: evaluations, pruned, invalid, crashed, generations, stop reason."
    end

    attribute :scores, :map do
      allow_nil? false
      public? true
      default %{}
      description "The winner's error, complexity and per-line scores."
    end

    attribute :confirmed_by, :string do
      allow_nil? true
      public? true
      writable? false
      description "The person who confirmed — the author of record (ADR 0028)."
    end

    attribute :rejected_by, :string do
      allow_nil? true
      public? true
      writable? false
      description "The person who rejected."
    end

    create_timestamp :proposed_at
    update_timestamp :decided_at
  end

  policies do
    # Confirming or declining a detector is a person's act (ADR 0047): the
    # person gate precedes the bypasses — a bypass only covers what follows it.
    policy action([:confirm, :reject]) do
      authorize_if AshEnterprise.SystemOne.Checks.PersonActor
    end

    # Proposing is machinery the platform may run on its own.
    bypass AshPlatform.Security.Checks.SystemActor do
      authorize_if always()
    end

    policy always() do
      authorize_if AshPlatform.Security.Checks.RoleGrant
      authorize_if AshPlatform.Security.Checks.SharedWithActor
      authorize_if AshPlatform.Security.Checks.HierarchyGrant
    end
  end

  actions do
    read :read do
      primary? true
    end

    create :propose do
      description """
      Files a mined detector: the pattern must compile, the canonical key
      is derived, and nothing else happens — no law changes.
      """

      accept [
        :law_id,
        :detector,
        :corpus_digest,
        :held_out,
        :proposer,
        :search_seed,
        :search_stats,
        :scores
      ]

      change AshEnterprise.SystemOne.LawProposal.Changes.CompileDetector
    end

    update :confirm do
      description "A person adopts the detector: it becomes data they land as an extra_laws entry."
      accept []
      require_atomic? false

      validate attribute_equals(:status, :proposed) do
        message "only a proposed detector can be confirmed"
      end

      change {AshEnterprise.SystemOne.DmnTableProposal.Changes.RecordPerson, to: :confirmed_by}
      change set_attribute(:status, :confirmed)
    end

    update :reject do
      description "A person declines the detector."
      accept []

      validate attribute_equals(:status, :proposed) do
        message "only a proposed detector can be rejected"
      end

      change {AshEnterprise.SystemOne.DmnTableProposal.Changes.RecordPerson, to: :rejected_by}
      change set_attribute(:status, :rejected)
    end
  end

  @doc """
  Renders a confirmed proposal's detector as the exact
  `AshAgentTools.Laws.Source` snippet and the `config` line the person
  lands. The person's act declares; this renders.
  """
  @spec to_dsl(term()) :: %{required(String.t()) => String.t()}
  def to_dsl(proposal) do
    detector = proposal.detector
    pattern = detector["pattern"] || detector[:pattern]
    tier = to_string(detector["tier"] || detector[:tier] || :likely)
    paths = detector["paths"] || detector[:paths] || []

    paths_line =
      if paths == [] do
        ""
      else
        ",\n       paths: ~w(#{Enum.join(paths, " ")})"
      end

    %{
      "module" =>
        ~s(defmodule AshEnterprise.Laws.Mined.#{proposal_name(proposal)} do\n  use AshAgentTools.Laws.Source\n\n  @impl true\n  def laws do\n    [%{\n      id: "#{proposal.law_id}",\n      name: "mined_#{proposal.law_id}",\n      category: :code,\n      title: "Mined from the recorded corpus",\n      summary: "Proposed by #{proposal.proposer}; confirmed by #{proposal.confirmed_by || "pending"}.",\n      detectors: [\n        %{kind: :line, tier: :#{tier}, pattern: ~r{#{pattern}}#{paths_line}}\n      ]\n    }]\n  end\nend),
      "config" =>
        ~s(config :ash_agent_tools, extra_laws: [AshEnterprise.Laws.Mined.#{proposal_name(proposal)}])
    }
  end

  defp proposal_name(proposal) do
    "L#{proposal.law_id}#{String.slice(proposal.detector_digest || "", 0, 6)}"
  end
end
