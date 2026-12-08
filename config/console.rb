# frozen_string_literal: true

# Loaded by the console gem (Console::Config.load, evaluated on its Config) for the logger Falcon
# and Async write to. Keeps a browser closing a tab from logging a crash-like backtrace
# (Colmena::QuietHangups).
require_relative "../lib/colmena/quiet_hangups"

def make_output(...) = Colmena::QuietHangups.new(super)
