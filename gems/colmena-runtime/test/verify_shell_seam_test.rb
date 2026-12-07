# frozen_string_literal: true

require "test_helper"

# Group 0, Hardening & deploy (the app's test/verify/VERIFICATION.md): what nexo_ai 0.17 and
# ruby_llm 2.2.3 do that Colmena::ShellRunner and Hooks::LocalSandbox rely on.
class VerifyShellSeamTest < Minitest::Test
  include ColmenaRuntimeTest

  # The ruby_llm contract: an object answering supported? and run (reason optional).
  Contract = Struct.new(:supported) do
    def supported? = supported

    def reason = "not here"

    def run(*) = raise("never called")
  end

  # Unpatched, Nexo refuses an unsupported contract on the first #shell with ConfigurationError,
  # which Tools::Shell doesn't rescue: the run would fail. So the seam answers the tool itself.
  def test_nexo_raises_configuration_error_for_an_unsupported_contract
    local = Nexo::Sandboxes::Local
    sandbox = local.allocate
    local.instance_method(:initialize).super_method.bind_call(sandbox, cwd: Dir.tmpdir, isolation: Contract.new(false))

    error = assert_raises(Nexo::ConfigurationError) { local.instance_method(:shell).super_method.bind_call(sandbox, "true") }
    assert_match(/cannot run on this machine\. not here/, error.message)
  end

  # Tools::Shell answers NotImplementedError as {error: message}: the model gets the error.
  def test_shell_tool_rescues_not_implemented
    sandbox = Struct.new(:x) { def shell(*) = raise(NotImplementedError, "sandbox unavailable") }.new
    tool = Nexo::Tools::Shell.new(sandbox:, permissions: Nexo::Permissions.new(mode: :auto))

    assert_equal({error: "sandbox unavailable"}, tool.execute(command: "ls"))
  end

  # Every way a package can ask for a local sandbox builds it through Local#initialize, where
  # Hooks::LocalSandbox is prepended: the symbol, the Hash form and a pre-built instance.
  def test_every_local_form_goes_through_initialize
    built = [Nexo::Sandboxes.resolve(:local), Nexo::Sandboxes.resolve({type: :local, isolation: :none}), Nexo::Sandboxes::Local.new(isolation: :confined)]

    assert built.all? { it.isolation.is_a?(Colmena::ShellRunner) }
    assert_includes Nexo::Sandboxes::Local.ancestors, Colmena::Worker::Hooks::LocalSandbox
  end
end
