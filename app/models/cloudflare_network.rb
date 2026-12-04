require "ipaddr"

# Cloudflare's own addresses (https://www.cloudflare.com/ips/, checked
# 2026-12-04). A request whose nearest outside address is one of these came
# through Cloudflare, so its CF-Connecting-IP header (the visitor) can be
# believed. Anyone reaching the server directly can write that header
# themselves, so it is ignored for them.
module CloudflareNetwork
  RANGES = %w[
    173.245.48.0/20 103.21.244.0/22 103.22.200.0/22 103.31.4.0/22 141.101.64.0/18
    108.162.192.0/18 190.93.240.0/20 188.114.96.0/20 197.234.240.0/22 198.41.128.0/17
    162.158.0.0/15 104.16.0.0/13 104.24.0.0/14 172.64.0.0/13 131.0.72.0/22
    2400:cb00::/32 2606:4700::/32 2803:f800::/32 2405:b500::/32 2405:8100::/32
    2a06:98c0::/29 2c0f:f248::/32
  ].map { |range| IPAddr.new(range) }.freeze

  def self.include?(ip)
    address = IPAddr.new(ip.to_s)
    RANGES.any? { |range| range.family == address.family && range.include?(address) }
  rescue IPAddr::Error
    false
  end

  # The visitor's address: Cloudflare's word for it when the request came
  # through Cloudflare, otherwise the address that connected.
  def self.visitor_ip(request)
    peer = request.remote_ip
    passed_on = request.headers["CF-Connecting-IP"].to_s.strip
    passed_on.present? && include?(peer) ? passed_on : peer
  end
end
