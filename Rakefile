# frozen_string_literal: true

require_relative "config/boot"
require "rake/testtask"

Dir[File.expand_path("lib/tasks/*.rake", __dir__)].each { |task| load task }

Rake::TestTask.new(:test) do |t|
  t.libs << "test"
  t.pattern = "test/**/*_test.rb"
  t.warning = false
end

task default: :test
