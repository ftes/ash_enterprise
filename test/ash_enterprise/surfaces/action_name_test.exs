defmodule AshEnterprise.Surfaces.ActionNameTest do
  @moduledoc """
  An action is named the way a page that offers it names it, else by what it declares it does,
  in the reader's language.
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

  test "a tool's name and a target lead back to the action" do
    assert ActionName.of_tool("licence_document_read_text") == {LicenceDocument, :read_text}
    assert ActionName.of_tool("no_such_tool") == nil

    assert ActionName.of_target("AshEnterprise.Credentialing.LicenceDocument.read_text@b10d03ee") ==
             {LicenceDocument, :read_text}

    assert ActionName.of_target("Nowhere.nothing") == nil
    assert ActionName.of_target(nil) == nil
  end
end
