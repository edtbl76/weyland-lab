# frozen_string_literal: true

# C3 in Rails's idiom: rescue_from turns a Golden::ApiError (C2's rules, a missing item, readiness) and any other
# error into the one envelope; the detail of an unhandled error goes to the log, never to the client.
class ApplicationController < ActionController::API
  rescue_from StandardError do |e|
    runtime.log.call(Golden.error_line(rid, e.message))
    render_envelope(Golden::ApiError.internal)
  end

  rescue_from Golden::ApiError do |e|
    render_envelope(e)
  end

  private

  def runtime = Golden.runtime
  def rid = request.env[Golden::REQUEST_ID_ENV]

  def render_envelope(error)
    render json: Golden.envelope(error, rid), status: error.status
  end
end
