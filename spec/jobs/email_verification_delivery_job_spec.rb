# frozen_string_literal: true

require 'rails_helper'

RSpec.describe EmailVerificationDeliveryJob, type: :job do
  it 'enqueues after commit and carries only the user ID' do
    user = create_user
    job = described_class.new(user.id)

    expect([described_class.enqueue_after_transaction_commit, job.arguments]).to eq([true, [user.id]])
  end

  it 'delivers for an active unverified user without establishing tenant context' do
    user = create_user
    allow(Authentication::EmailVerifications).to receive(:deliver).with(user).and_return(true)
    log_output = StringIO.new
    previous_logger = Rails.logger
    Rails.logger = Logger.new(log_output)
    job = described_class.new(user.id)

    job.perform_now

    expect(Authentication::EmailVerifications).to have_received(:deliver).with(user)
    expect([Current.user, Current.organization, Current.membership,
            ActiveRecord::Base.connection.select_value(
              "SELECT NULLIF(current_setting('app.current_organization_id', true), '')"
            ), log_output.string.include?(user.id), log_output.string.include?(user.email),
            log_output.string.include?(job.job_id), log_output.string.include?(described_class.name)])
      .to eq([nil, nil, nil, nil, true, false, true, true])
  ensure
    Rails.logger = previous_logger if previous_logger
  end

  it 'skips malformed and unavailable user IDs' do
    user = create_user
    user.update!(status: 'suspended')
    allow(Authentication::EmailVerifications).to receive(:deliver)

    described_class.perform_now('invalid-id')
    described_class.perform_now(user.id)
    described_class.perform_now(SecureRandom.uuid)

    expect(Authentication::EmailVerifications).not_to have_received(:deliver)
  end

  private

  def create_user
    User.create!(email: "job-#{SecureRandom.hex(8)}@example.test", password: 'correct horse battery')
  end
end
