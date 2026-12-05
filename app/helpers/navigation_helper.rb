# The site header: which links a person sees, and which one is current.
module NavigationHelper
  NavLink = Struct.new(:label, :path, :controllers)

  # The links everyone looks for, in the order of the old site's menu.
  def primary_nav_links
    [
      NavLink.new("Home", root_path, %w[home]),
      NavLink.new("Calendar", calendar_path, %w[calendar]),
      (NavLink.new("People", users_path, %w[users]) if can?(:read, User)),
      (NavLink.new("Tools", resources_path, %w[resources resource_categories]) if can?(:read, Resource)),
      (NavLink.new("Laser", laser_path, %w[laser]) if user_signed_in?),
      (NavLink.new("Certifications", certifications_path, %w[certifications user_certifications]) if user_signed_in? && can?(:read, Certification)),
      (NavLink.new("Analytics", analytics_path, %w[analytics]) if user_signed_in?),
      (NavLink.new("Devices", devices_path, %w[devices marquee]) if can?(:use, :marquee)),
    ].compact
  end

  # One menu per role, each holding only the pages the person may use:
  # [[label, [NavLink, ...]], ...]. A role with no pages is left out.
  #
  # Event requests sit in the Admin menu when there is one, so a full admin
  # header keeps to one row; a reviewer who is not an admin gets an Events
  # menu of their own.
  def role_nav_groups
    requests = (NavLink.new("Event requests", event_requests_path, %w[event_requests]) if can?(:review, EventRequest))
    admin = [
      (NavLink.new("Access cards", cards_path, %w[cards]) if can?(:manage, Card)),
      (NavLink.new("Door log", door_logs_path, %w[door_logs]) if can?(:read, DoorLog)),
      (NavLink.new("Waivers", contracts_path, %w[contracts]) if can?(:read, Contract)),
      (NavLink.new("Audit log", audit_events_path, %w[audit_events]) if can?(:read, AuditEvent)),
      (NavLink.new("Settings", settings_path, %w[settings]) if can?(:read, Setting)),
    ].compact
    groups = [
      ["Treasurer", [
        (NavLink.new("Payments", payments_path, %w[payments]) if can?(:create, Payment)),
        (NavLink.new("PayPal", paypal_csvs_path, %w[paypal_csvs]) if can?(:manage, PaypalCsv)),
      ]],
      ["Events", [(requests if admin.empty?)]],
      ["Admin", [(requests if admin.any?), *admin]],
    ]
    groups.map { |label, links| [label, links.compact] }.reject { |_label, links| links.empty? }
  end

  def nav_current?(link)
    link.controllers.include?(controller_name)
  end

  def nav_link(link)
    current = nav_current?(link)
    link_to link.label, link.path, class: ("on" if current), "aria-current": ("page" if current)
  end

  # The page title: what the view set with content_for(:title), else the
  # section name.
  def page_title
    title = content_for?(:title) ? content_for(:title) : controller_name.humanize
    # safe_join keeps a title that is already escaped from being escaped twice.
    safe_join([("Staging: " if staging_notice), title, " · HeatSync Members"].compact)
  end

  # Text for the bar across the top of a staging copy; nil in production.
  def staging_notice
    ENV["STAGING_NOTICE"].presence
  end
end
