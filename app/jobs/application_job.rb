# frozen_string_literal: true

class ApplicationJob < ActiveJob::Base
  around_perform :log_execution

  private

  def log_execution
    yield
    log_job_event(:info, 'job_completed')
  rescue StandardError => e
    failure = { error_class: e.class.name }
    failure[:failure_class] = e.failure_class if e.respond_to?(:failure_class)
    log_job_event(:error, 'job_failed', **failure)
    raise
  end

  def log_job_event(level, event, **attributes)
    metadata = job_log_context.merge(event: event).merge(attributes)
    Rails.logger.public_send(level, metadata)
  end

  def job_log_context
    { job_id: job_id, job_class: self.class.name }
  end
end
