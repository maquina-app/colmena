# frozen_string_literal: true

require "test_helper"
require "json"
require "socket"
require "tmpdir"

# Group 0, Hardening & deploy (VERIFICATION.md): a Colmena::ShellRunner sandbox nested inside the
# worker's own (Workers::Sandbox through Workers::Launch#run, as a worker runs) has no TCP, can't
# reach the egress broker's unix socket, writes only to its workspace, and can't open the
# worker's /proc/<pid>/mem or environ.
class NestedShellVerifyTest < ColmenaTest
  SCRIPT = <<~'RUBY'
    require "json"
    require "tmpdir"
    require "colmena/shell_runner"
    port, egress = ARGV
    workspace = Dir.mktmpdir("ws")
    runner = Colmena::ShellRunner.new(workspace:)
    out = {supported: runner.supported?, backend: runner.backend.to_s}
    if runner.supported?
      sh = ->(command) { runner.run("sh", "-c", command, timeout: 20) }
      out[:tcp] = sh.("ruby -rsocket -e 'TCPSocket.new(%(127.0.0.1), #{port}).close' && echo reached").stdout
      out[:egress] = sh.("ruby -rsocket -e 'UNIXSocket.new(%(#{egress})).close' && echo reached").stdout
      out[:write] = sh.("echo hola > note.txt; echo x > #{ENV["TMPDIR"]}/outside.txt").exit_code
      out[:workspace_file] = File.exist?(File.join(workspace, "note.txt"))
      out[:outside_file] = File.exist?(File.join(ENV["TMPDIR"], "outside.txt"))
      out[:proc] = sh.(%(ruby -e '%w[mem environ].each { |f| begin; File.open("/proc/#{Process.pid}/" + f, "rb").read(1); puts f + " opened"; rescue SystemCallError, IOError => e; puts f + " " + e.class.name; end }')).stdout
      out[:env] = sh.("env | cut -d= -f1 | sort | tr '\\n' ' '").stdout
      out[:tmpdir] = sh.("echo $TMPDIR").stdout.strip
      out[:worker_tmpdir] = ENV["TMPDIR"]
    end
    puts JSON.generate(out)
  RUBY

  test "a nested shell sandbox has no network, writes only its workspace and can't read the worker" do
    require_sandbox!(Workers::Sandbox)

    Dir.mktmpdir("nested-shell") do |dir|
      %w[app bundle tmp].each { FileUtils.mkdir_p(File.join(dir, it)) }
      Workers::Launch.socket_dir do |socket_dir|
        launch = Workers::Launch.new(dir, socket_dir:)
        listener = TCPServer.new("127.0.0.1", 0)
        egress = UNIXServer.new(launch.egress_path.to_s)
        result, found = launch.run(*Workers::Launch::RUBY, "-e", SCRIPT, listener.addr[1].to_s, launch.egress_path.to_s, timeout: 120) { nil }
        answer = JSON.parse(result.stdout.lines.last.to_s, symbolize_names: true)

        skip "the nested shell sandbox can't run on #{found.backend} here" unless answer[:supported]
        assert_equal Workers::Launch::NESTED.fetch(found.backend.to_sym, found.backend.to_sym).to_s, answer[:backend]
        refute_includes answer[:tcp], "reached"
        refute_includes answer[:egress], "reached"
        assert answer[:workspace_file]
        refute answer[:outside_file], "a command wrote outside its workspace"
        refute_match(/opened/, answer[:proc])
        # mxc's Landlock backend adds TMPDIR: a private scratch directory of its own per command.
        assert_empty answer[:env].split - %w[HOME LANG PATH PWD OLDPWD SHLVL _ TMPDIR], "only PATH, LANG and HOME (plus what sh and mxc set)"
        refute_equal answer[:worker_tmpdir], answer[:tmpdir], "a command got the worker's TMPDIR"
        assert_includes answer[:env].split, "HOME"
        refute_match(/COLMENA_EGRESS|BUNDLE_GEMFILE/, answer[:env])
      ensure
        listener&.close
        egress&.close
      end
    end
  end
end
