# frozen_string_literal: true

require "test_helper"

class InstallerTest < ColmenaTest
  # The cell's seam: records what it was asked to unpack and writes the given lockfile there.
  Cell = Struct.new(:lockfile, :calls) do
    def unpack(path, into:)
      calls << [path, into]
      File.write(File.join(into, "Gemfile.lock"), lockfile)
      []
    end
  end

  LOCK = <<~LOCK
    GEM
      remote: https://rubygems.org/
      specs:
        nexo_ai (%s)
          ruby_llm (>= 1.5)
  LOCK

  test "unsupported ruby is blocking" do
    version = package_versions(:triage_150)
    version.manifest = version.manifest.merge("runtime" => {"ruby" => ">= 3.3, < 3.4"})
    cell = Cell.new(format(LOCK, "0.17.0"), [])

    findings = Intake::Installer.new(cell:, ruby_version: "4.0.10").call(version)

    assert_equal [%w[s4 unsupported_ruby high]], findings.map { it.values_at("stage", "category", "severity") }
    assert_empty cell.calls, "nothing unpacked for a Ruby this server doesn't run"
    finding = version.findings.build(findings.first)
    assert_equal "runtime.ruby en nexo.yml no incluye el Ruby de este servidor, 4.0.10. Colmena corre un solo Ruby.",
      I18n.with_locale(:es) { I18n.t("agents.findings.details.unsupported_ruby", version: finding.data["version"]) }
  end

  test "isolation: container is blocking and nothing is installed; process passes" do
    version = package_versions(:triage_150)
    version.manifest = version.manifest.merge("isolation" => "container")
    cell = Cell.new(format(LOCK, "0.17.0"), [])

    findings = Intake::Installer.new(cell:, ruby_version: "4.0.10").call(version)

    assert_equal [%w[s4 unsupported_isolation high nexo.yml]], findings.map { it.values_at("stage", "category", "severity", "path") }
    assert_equal "isolation", findings.first.dig("data", "key")
    assert_empty cell.calls
    finding = version.findings.build(findings.first)
    assert_equal ["Este servidor ejecuta los agentes como procesos, no en contenedores", "Quita isolation: container de nexo.yml para ejecutarlo aquí."],
      I18n.with_locale(:es) { [finding.headline, finding.detail] }
    assert_equal "This server runs agents as processes, not containers", I18n.with_locale(:en) { finding.headline }
    version.manifest = version.manifest.merge("isolation" => "process")
    assert_nil Intake::Installer.new(cell:, ruby_version: "4.0.10").unsupported_isolation(version)
  end

  test "a lockfile outside nexo_ai ~> 0.17 is blocking" do
    version = package_versions(:triage_150)
    cell = Cell.new(format(LOCK, "0.12.0"), [])

    findings = Intake::Installer.new(cell:, ruby_version: "4.0.10").call(version)

    assert_equal [%w[s4 unsupported_nexo high]], findings.map { it.values_at("stage", "category", "severity") }
    assert_equal [[version.path, version.runtime_path.join("app")]], cell.calls
    assert_equal "0.12.0", findings.first.dig("data", "version")
  end

  test "a failed bundle install keeps the tail of Bundler's output, without server paths" do
    runtime = Pathname("/srv/storage/runtimes/abc123")
    output = "Fetching gem metadata\n#{"Installing x\n" * 20}\nGem::Ext::BuildError: ERROR: Failed to build gem native extension.\n" \
      "    #{runtime}/bundle/ruby/4.0.0/gems/json-2.19.0/ext/json\n#{RbConfig::CONFIG["prefix"]}/bin/ruby extconf.rb\n"

    tail = Intake::Installer.tail(output, runtime)

    assert_equal 8, tail.lines.size
    assert_includes tail, "Gem::Ext::BuildError"
    assert_includes tail, "<runtime>/bundle/ruby/4.0.0/gems/json-2.19.0/ext/json"
    assert_includes tail, "<ruby>/bin/ruby extconf.rb"
    assert_nil Intake::Installer.tail(" \n", runtime)
    assert_equal 800, Intake::Installer.tail("gem " * 500, runtime).size
    assert_equal "<colmena>/gems/colmena-runtime/lib/colmena/fd_chmod.rb:32",
      Intake::Installer.tail("#{Colmena.root}/gems/colmena-runtime/lib/colmena/fd_chmod.rb:32", runtime), "only whole path prefixes"
    assert_equal "Could not fetch specs from https://[credentials]@gems.example.com/",
      Intake::Installer.tail("Could not fetch specs from https://deploy:s3cr3t-t0ken@gems.example.com/", runtime), "credentials Bundler didn't filter"

    finding = package_versions(:triage_150).findings.build(stage: "s4", category: "install_failed", severity: "high", path: "Gemfile.lock",
      message: "bundle install exited with 5", data: {"reason" => "output", "detail" => "Gem::Ext::BuildError"})
    assert_equal "Bundler couldn't install the package's Gemfile.lock: Gem::Ext::BuildError", I18n.with_locale(:en) { finding.detail }
  end

  test "rubygems.org sources include its index host" do
    Dir.mktmpdir do |dir|
      lockfile = File.join(dir, "Gemfile.lock")
      File.write(lockfile, format(LOCK, "0.17.0") + "\nGEM\n  remote: https://gems.example.com/\n")

      assert_equal %w[https://rubygems.org https://index.rubygems.org https://gems.example.com], Intake::Installer.sources(lockfile)
    end
  end

  test "a host without the worker sandbox records sandbox_unavailable" do
    version = package_versions(:triage_150)
    launch = Class.new(Workers::Launch) { def availability = Workers::Launch::Availability.new(supported: false, backend: "", user: "x", same_user: true, reason: "no") }

    findings = Intake::Installer.new(cell: Cell.new(format(LOCK, "0.17.0"), []), launch:, ruby_version: "4.0.10").call(version)

    assert_equal [%w[s0 sandbox_unavailable high]], findings.map { it.values_at("stage", "category", "severity") }
  end
end
