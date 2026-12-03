# frozen_string_literal: true

require "test_helper"

class RackAttackTest < RouteTest
  test "blocks scanner paths" do
    %w[/wp-login.php /index.php /.env /.git/config].each do |path|
      get path

      assert_equal 403, last_response.status, path
    end
  end
end
