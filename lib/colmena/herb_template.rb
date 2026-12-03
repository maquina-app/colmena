# frozen_string_literal: true

require "tilt"
require "tilt/herb"
require "herb/engine/validators"

module Colmena
  # Tilt's Herb template with HTML escaping on and Herb's SecurityValidator as a fatal check.
  # A template with ERB output in an unsafe position raises Herb::Engine::CompilationError
  # when it is compiled, which App.precompile_views! does at boot.
  # Validators are visitors that collect diagnostics, so each template gets a fresh one.
  class HerbTemplate < Tilt::HerbTemplate
    def prepare
      @options[:escape] = true unless @options.key?(:escape)
      @options[:visitors] = [Herb::Engine::Validators::SecurityValidator.new(fatal: true)]
      super
    end
  end
end

# Roda's render plugin resolves the engine through Tilt, so .html.erb must map here.
Tilt.register Colmena::HerbTemplate, "html.erb"
