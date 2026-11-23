# Answers GET /health before anything else in the stack (including ActionDispatch::SSL),
# so kamal-proxy's plain-HTTP health checks never get a force_ssl redirect and never touch
# routing, authentication or tenancy. Kamal's proxy.healthcheck.path points here.
class HealthMiddleware
  PATH = "/health".freeze

  def initialize(app)
    @app = app
  end

  def call(env)
    return @app.call(env) unless env["PATH_INFO"] == PATH

    body = %({"status":"ok","time":"#{Time.now.utc.iso8601}"})
    [200, { "content-type" => "application/json", "cache-control" => "no-store" }, [body]]
  end
end

Rails.application.config.middleware.insert_before 0, HealthMiddleware
