# Browser origins allowed to call the API. Comma-separated CORS_ALLOWED_ORIGINS
# (declared in config/deploy/env.manifest; defaults to https://FRONTEND_DOMAIN).
# Entries starting with "*." also allow any subdomain (e.g. tenant subdomains).
Rails.application.config.middleware.insert_before 0, Rack::Cors do
  configured = ENV.fetch("CORS_ALLOWED_ORIGINS", ENV.fetch("FRONTEND_URL", "")).split(",").map(&:strip).reject(&:empty?)

  origins_list = configured.map do |origin|
    if origin.include?("://*.")
      scheme, host = origin.split("://*.", 2)
      %r{\A#{Regexp.escape(scheme)}://([a-z0-9-]+\.)+#{Regexp.escape(host)}\z}
    else
      origin
    end
  end

  allow do
    origins(*origins_list)
    resource "*",
      headers: :any,
      expose: %w[Authorization],
      methods: %i[get post put patch delete options head],
      credentials: true
  end
end
