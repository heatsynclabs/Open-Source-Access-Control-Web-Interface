require "test_helper"

class CloudflareNetworkTest < ActiveSupport::TestCase
  def request_from(peer, cf_header = nil)
    env = Rack::MockRequest.env_for("/events/propose", "REMOTE_ADDR" => peer)
    env["HTTP_CF_CONNECTING_IP"] = cf_header if cf_header
    ActionDispatch::Request.new(env)
  end

  test "Cloudflare's word is taken only on requests from Cloudflare" do
    assert_equal "203.0.113.9", CloudflareNetwork.visitor_ip(request_from("172.70.1.2", "203.0.113.9"))
    assert_equal "203.0.113.9", CloudflareNetwork.visitor_ip(request_from("2606:4700::1", "203.0.113.9"))
    # Straight to the server, header written by the sender: ignored.
    assert_equal "198.51.100.7", CloudflareNetwork.visitor_ip(request_from("198.51.100.7", "203.0.113.9"))
    assert_equal "198.51.100.7", CloudflareNetwork.visitor_ip(request_from("198.51.100.7"))
  end

  test "odd addresses are not Cloudflare" do
    refute CloudflareNetwork.include?("not an ip")
    refute CloudflareNetwork.include?("")
    assert CloudflareNetwork.include?("104.16.0.1")
    refute CloudflareNetwork.include?("10.0.0.1")
  end
end
