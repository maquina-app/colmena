# Architecture rules for Colmena, checked by `mise exec -- bin/archspec check` (step in bin/ci).
# Not a Rails app, so no :vanilla_rails preset: components are declared by hand.
# Verified on archspec 1.3.0: each rule below reported a planted violation. A directory with no
# component is unchecked, so declare one before adding code there.

architecture :ruby_conventions

component :routes, in: "app/routes/**/*.rb"
component :models, in: "app/models/**/*.rb"
component :runtime, in: "app/runtime/**/*.rb"
component :intake, in: "app/intake/**/*.rb"
component :workers, in: "app/workers/**/*.rb"
component :helpers, in: "app/helpers/**/*.rb"
component :policies, in: "app/policies/**/*.rb"
component :lib, in: "lib/colmena/**/*.rb"

# Thin routes: find/build, call one model method, redirect or render.
routes.can_only_use :models, :helpers, :policies, :runtime, :lib

# Models never reach up into HTTP or views.
models
  .cannot_use(:routes, :helpers, :intake)
  .cannot_call(:redirect, :view, :render, :halt, :params, :session, receiver: :none)

# Long-lived tasks and intake are background code: no HTTP context.
runtime.cannot_use(:routes, :helpers, :policies)
intake.cannot_use(:routes, :helpers, :policies, :runtime)
# Confinement for package code (sandbox, launch, egress): takes paths and hosts, never records.
workers.cannot_use(:routes, :helpers, :policies, :runtime, :models)

# Helpers format; they don't run work.
helpers.cannot_use(:routes, :runtime, :intake)

# Shared library code depends on nothing in app/.
lib.cannot_use(:routes, :models, :runtime, :intake, :helpers, :policies)

# The mxc sandbox stays with confinement: only app/intake/ and app/workers/ (and bin/colmena,
# which Archspec doesn't scan) may name MXC. `require "mxc"` is caught by test/boundary_test.rb, which Archspec
# can't express.
[routes, models, runtime, helpers, policies, lib].each do |component|
  component.cannot_reference_constants "MXC", because: "mxc is loaded only by app/intake and app/workers"
end
