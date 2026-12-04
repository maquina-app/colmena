# frozen_string_literal: true

require "test_helper"

class PublicAddressTest < ColmenaTest
  test "refuses private, loopback, link-local and mapped addresses" do
    %w[
      127.0.0.1 10.0.0.5 169.254.169.254 ::ffff:192.168.1.1 100.64.0.1 ::1 fe80::1 fd00::1 0.0.0.0
      ::7f00:1 64:ff9b::7f00:1 2002:7f00:1:: 224.0.0.1 255.255.255.255 198.18.0.1 ff02::1
    ].each do |address|
      assert_equal :private_address, check(address), address
    end
  end

  test "accepts a public address" do
    assert_nil check("93.184.215.14")
    assert_nil check("2606:2800:220:1:248:1893:25c8:1946")
  end

  test "one private address among public ones is refused" do
    assert_equal :private_address, Colmena::PublicAddress.check("https://mixed.example", resolver: FakeResolver.new(["93.184.215.14", "192.168.0.10"]))
  end

  test "an unresolvable host is unreachable" do
    resolver = Struct.new(:x) { def getaddrinfo(*) = raise(SocketError, "no such host") }.new

    assert_equal :unreachable, Colmena::PublicAddress.check("https://nowhere.invalid", resolver:)
    assert_equal :unreachable, Colmena::PublicAddress.check("https://empty.example", resolver: FakeResolver.new([]))
  end

  private

  def check(address) = Colmena::PublicAddress.check("https://host.example/mcp", resolver: FakeResolver.new([address]))
end
