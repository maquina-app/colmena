# frozen_string_literal: true

require "net/http"
require "openssl"

module Colmena
  # A started Net::HTTP to the first of `addresses` (already checked by the caller, e.g. with
  # PublicAddress) that accepts a connection, keeping the URL's host for TLS and the Host header.
  # A host may publish an IPv6 address this server has no route to (Errno::EHOSTUNREACH), so each
  # is tried in turn; the last one's error is raised when none connects. Only connecting is
  # retried: nothing has been written yet. The caller finishes the connection.
  module PinnedHttp
    CONNECT_ERRORS = [SystemCallError, Net::OpenTimeout, OpenSSL::SSL::SSLError].freeze

    def self.start(uri, addresses, open_timeout:, read_timeout:)
      addresses.each_with_index do |address, index|
        http = Net::HTTP.new(uri.hostname, uri.port, nil) # nil: never a proxy from ENV, which would skip the address check
        http.ipaddr = address
        http.use_ssl = uri.scheme == "https"
        http.open_timeout = open_timeout
        http.read_timeout = http.write_timeout = read_timeout
        return http.start
      rescue *CONNECT_ERRORS
        raise if index == addresses.size - 1
      end
    end
  end
end
