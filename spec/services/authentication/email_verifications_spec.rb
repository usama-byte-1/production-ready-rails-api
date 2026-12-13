# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Authentication::EmailVerifications do
  before { ActionMailer::Base.deliveries.clear }

  it 'delivers a verification message from a job without storing the raw token' do
    user = create_unverified_user

    expect { EmailVerificationDeliveryJob.perform_now(user.id) }
      .to change(ActionMailer::Base.deliveries, :count).by(1)

    message = ActionMailer::Base.deliveries.sole
    token = message.body.encoded[/#token=(ev_[A-Za-z0-9_-]+)/, 1]
    expect(message.to).to eq([user.email])
    expect(token).to be_present
    expect(EmailVerificationToken.exists?(token_digest: Authentication::TokenIssuer.digest_token(token))).to be(true)
    expect(user.reload.email_verified_at).to be_nil
  end

  it 'verifies an address once and invalidates other outstanding verification tokens' do
    user = create_unverified_user
    accepted_token = described_class.issue(user)
    unused_token = described_class.issue(user)
    accepted_record = EmailVerificationToken.find_by!(
      token_digest: Authentication::TokenIssuer.digest_token(accepted_token)
    )
    unused_record = EmailVerificationToken.find_by!(
      token_digest: Authentication::TokenIssuer.digest_token(unused_token)
    )

    expect(described_class.verify(accepted_token)).to be(true)
    expect(user.reload.email_verified_at).to be_present
    expect(accepted_record.reload.used_at).to be_present
    expect(unused_record.reload.used_at).to be_present
  end

  it 'invalidates a failed delivery token, logs no token, and lets Sidekiq retry the job' do
    user = create_unverified_user
    raw_token = "ev_#{SecureRandom.urlsafe_base64(32)}"
    log_output = StringIO.new
    previous_logger = Rails.logger
    Rails.logger = Logger.new(log_output)
    allow(Authentication::TokenIssuer).to receive(:generate_token).with('ev_').and_return(raw_token)
    mailer = instance_double(ActionMailer::MessageDelivery)
    allow(mailer).to receive(:deliver_now).and_raise(IOError, "mail transport failed for #{raw_token}")
    allow(EmailVerificationMailer).to receive(:with).with(email: user.email, token: raw_token)
                                                    .and_return(instance_double(EmailVerificationMailer,
                                                                                verify: mailer))

    expect { EmailVerificationDeliveryJob.perform_now(user.id) }
      .to raise_error(Authentication::EmailVerificationDeliveryError, 'IOError') do |error|
        expect([error.cause.nil?, error.message.include?(raw_token)]).to eq([true, false])
      end

    token = EmailVerificationToken.find_by!(token_digest: Authentication::TokenIssuer.digest_token(raw_token))
    expect(token.used_at).to be_present
    expect(log_output.string).not_to include(raw_token)
  ensure
    Rails.logger = previous_logger if previous_logger
  end

  it 'allows only one concurrent confirmation of a token' do
    user = create_unverified_user
    raw_token = described_class.issue(user)
    ready = Queue.new
    start = Queue.new
    outcomes = Queue.new

    threads = 2.times.map do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ready << true
          start.pop
          described_class.verify(raw_token)
          outcomes << :verified
        rescue Authentication::InvalidToken
          outcomes << :invalid_token
        end
      end
    end
    2.times { ready.pop }
    2.times { start << true }
    threads.each(&:join)

    expect(2.times.map { outcomes.pop }).to contain_exactly(:verified, :invalid_token)
    expect(user.reload.email_verified_at).to be_present
  end

  private

  def create_unverified_user
    User.create!(email: "unverified-#{SecureRandom.hex(6)}@example.test", password: 'correct horse battery')
  end
end
