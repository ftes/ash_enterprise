defmodule AshEnterprise.Surfaces.ActionNameTest do
  @moduledoc """
  An action is named the way a page that offers it names it, else by what it declares it does,
  in the reader's language. An agent is named by its label, else by its key.
  """

  use ExUnit.Case, async: true

  alias AshEnterprise.Credentialing.{Credential, LicenceDocument}
  alias AshEnterprise.Surfaces.ActionName

  test "the words a page declares for the action win" do
    assert ActionName.say(Credential, :request_activation, "en") == "Ask to activate"
    assert ActionName.say(Credential, :request_activation, "fr") == "Demander l’activation"
  end

  test "otherwise it is named by what it declares it does, and to what" do
    assert ActionName.say(LicenceDocument, :read_text, "en") == "Reading: Licence document"
    assert ActionName.say(LicenceDocument, :record_finding, "en") == "Proposal: Licence document"
    assert ActionName.say(LicenceDocument, :read_text, "fr") == "Lecture : Document de licence"
  end

  test "an agent is named by its label, in the reader's language, and by its key without one" do
    assert ActionName.agent("Licence reader", "credentialing.licence_reader", "en") ==
             "Licence reader"

    assert ActionName.agent("Licence reader", "credentialing.licence_reader", "fr") ==
             "Lecteur de licences"

    assert ActionName.agent(nil, "credentialing.licence_reader", "fr") ==
             "credentialing.licence_reader"

    assert ActionName.agent("", "assistant", "en") == "assistant"
  end

  test "every demo agent declares a label, and each has its French" do
    for agent <- [
          AshEnterprise.Assistant.Agent,
          AshEnterprise.Credentialing.FileReviewer,
          AshEnterprise.Credentialing.LicenceReader,
          AshEnterprise.Credentialing.LicenceReaderCandidate
        ] do
      %{key: key, label: label} = agent.__agent__()
      assert is_binary(label), "#{inspect(agent)} declares no label"

      french = ActionName.agent(label, key, "fr")
      assert french != key

      assert label == "Assistant" or french != label,
             "#{inspect(agent)}'s label #{inspect(label)} has no French"
    end
  end

  test "a tool's name and a target lead back to the action" do
    assert ActionName.of_tool("licence_document_read_text") == {LicenceDocument, :read_text}
    assert ActionName.of_tool("no_such_tool") == nil

    assert ActionName.of_target("AshEnterprise.Credentialing.LicenceDocument.read_text@b10d03ee") ==
             {LicenceDocument, :read_text}

    assert ActionName.of_target("Nowhere.nothing") == nil
    assert ActionName.of_target(nil) == nil
  end
end
