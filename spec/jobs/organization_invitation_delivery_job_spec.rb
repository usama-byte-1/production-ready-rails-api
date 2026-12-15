# frozen_string_literal: true

require 'rails_helper'

RSpec.describe OrganizationInvitationDeliveryJob, type: :job do
  before { ActionMailer::Base.deliveries.clear }

  it 'defers enqueueing until the tenant transaction commits' do
    expect(described_class.enqueue_after_transaction_commit).to be(true)
  end

  it 'delivers once using explicit organization and invitation IDs, then clears encrypted token material' do
    owner = create_tenant_user
    organization_id = create_tenant_organization(owner)
    invitee = create_tenant_user
    job_arguments = nil
    allow(described_class).to receive(:perform_later) do |*arguments|
      job_arguments = arguments
      double(successfully_enqueued?: true)
    end
    invitation = create_tenant_invitation(organization_id, owner, email: invitee.email)
    raw_token = OrganizationInvitations::TokenCipher.decrypt(invitation.delivery_token_ciphertext)

    described_class.perform_now(organization_id, invitation.id)
    first_delivery_count = ActionMailer::Base.deliveries.size
    delivered_token = ActionMailer::Base.deliveries.sole.body.encoded[/#token=(oi_[A-Za-z0-9_-]+)/, 1]
    stored_invitation = find_tenant_invitation(organization_id, owner, invitation.id)
    described_class.perform_now(organization_id, invitation.id)

    expect([job_arguments, first_delivery_count, delivered_token, stored_invitation.delivery_sent_at.present?,
            stored_invitation.delivery_token_ciphertext, ActionMailer::Base.deliveries.size])
      .to eq([[organization_id, invitation.id], 1, raw_token, true, nil, 1])
  end

  it 'keeps encrypted delivery data retryable and logs no token when mail delivery fails' do
    owner = create_tenant_user
    organization_id = create_tenant_organization(owner)
    invitation = create_tenant_invitation(organization_id, owner, email: 'retry@example.test')
    raw_token = OrganizationInvitations::TokenCipher.decrypt(invitation.delivery_token_ciphertext)
    log_output = StringIO.new
    previous_logger = Rails.logger
    Rails.logger = Logger.new(log_output)
    mail_delivery = double
    mail_message = double
    allow(OrganizationInvitationMailer).to receive(:with).and_return(mail_delivery)
    allow(mail_delivery).to receive(:invite).and_return(mail_message)
    allow(mail_message).to receive(:deliver_now).and_raise(IOError, "transport error #{raw_token}")

    job = described_class.new(organization_id, invitation.id)
    delivery_error = nil
    begin
      job.perform_now
    rescue described_class::DeliveryError => e
      delivery_error = e
    end
    expect([delivery_error.class, delivery_error.message.include?(raw_token), delivery_error.failure_class])
      .to eq([described_class::DeliveryError, false, 'IOError'])
    context_after_failure = [Current.user, Current.organization, Current.membership,
                             ActiveRecord::Base.connection.select_value(
                               "SELECT NULLIF(current_setting('app.current_organization_id', true), '')"
                             )]
    failed_invitation = find_tenant_invitation(organization_id, owner, invitation.id)
    expect([failed_invitation.delivery_token_ciphertext.present?, failed_invitation.delivery_sent_at,
            log_output.string.include?(raw_token), log_output.string.include?(job.job_id),
            log_output.string.include?(described_class.name), log_output.string.include?(organization_id),
            context_after_failure])
      .to eq([true, nil, false, true, true, true, [nil, nil, nil, nil]])

    allow(mail_message).to receive(:deliver_now).and_return(true)
    described_class.new(organization_id, invitation.id).perform_now
    expect(find_tenant_invitation(organization_id, owner, invitation.id).delivery_token_ciphertext).to be_nil
  ensure
    Rails.logger = previous_logger if previous_logger
  end

  it 'skips unavailable organizations and missing invitations without leaking tenant context' do
    owner = create_tenant_user
    archived_organization_id = create_tenant_organization(owner)
    active_organization_id = create_tenant_organization(owner, name: 'Another organization')
    invitation = create_tenant_invitation(archived_organization_id, owner, email: 'archived@example.test')
    TenantContext.with_authenticated_user(owner) do
      TenantContext.with_organization(archived_organization_id) do
        Current.organization.update!(status: 'archived')
      end
    end
    log_output = StringIO.new
    previous_logger = Rails.logger
    Rails.logger = Logger.new(log_output)

    described_class.perform_now(archived_organization_id, invitation.id)
    archived_context = current_database_tenant_context
    described_class.perform_now(active_organization_id, SecureRandom.uuid)
    missing_record_context = current_database_tenant_context
    described_class.perform_now(SecureRandom.uuid, invitation.id)
    missing_organization_context = current_database_tenant_context

    expect([ActionMailer::Base.deliveries.size, archived_context, missing_record_context,
            missing_organization_context, log_output.string.include?(invitation.email)])
      .to eq([0, [nil, nil, nil, nil, nil], [nil, nil, nil, nil, nil], [nil, nil, nil, nil, nil], false])
    expect(log_output.string).to include('organization_unavailable', 'invitation_missing')
  ensure
    Rails.logger = previous_logger if previous_logger
  end

  it 'expires stale invitations and ignores revoked invitations' do
    owner = create_tenant_user
    organization_id = create_tenant_organization(owner)
    expired = create_tenant_invitation(organization_id, owner, email: 'expired-job@example.test')
    revoked = create_tenant_invitation(organization_id, owner, email: 'revoked-job@example.test')
    TenantContext.with_authenticated_user(owner) do
      TenantContext.with_organization(organization_id) do
        expired.update!(expires_at: 1.minute.ago)
        OrganizationInvitations::Revoke.call(revoked.id)
      end
    end

    described_class.perform_now(organization_id, expired.id)
    described_class.perform_now(organization_id, revoked.id)
    expired = find_tenant_invitation(organization_id, owner, expired.id)
    revoked = find_tenant_invitation(organization_id, owner, revoked.id)

    expect([ActionMailer::Base.deliveries.size, expired.status, expired.delivery_token_ciphertext,
            revoked.status, revoked.delivery_token_ciphertext]).to eq([0, 'expired', nil, 'revoked', nil])
  end

  it 'does not expose an invitation from another organization through a tenant job' do
    first_owner = create_tenant_user
    first_organization_id = create_tenant_organization(first_owner)
    second_owner = create_tenant_user
    second_organization_id = create_tenant_organization(second_owner)
    invitation = create_tenant_invitation(second_organization_id, second_owner, email: 'private@example.test')

    described_class.perform_now(first_organization_id, invitation.id)
    context_after_job = current_database_tenant_context
    visible_invitations_without_context = OrganizationInvitation.count

    expect([ActionMailer::Base.deliveries.size, context_after_job, visible_invitations_without_context])
      .to eq([0, [nil, nil, nil, nil, nil], 0])
  end

  it 'uses the pooled connection safely for sequential jobs from different organizations' do
    first_owner = create_tenant_user
    first_organization_id = create_tenant_organization(first_owner)
    second_owner = create_tenant_user
    second_organization_id = create_tenant_organization(second_owner)
    first_invitation = create_tenant_invitation(first_organization_id, first_owner, email: 'first@example.test')
    second_invitation = create_tenant_invitation(second_organization_id, second_owner, email: 'second@example.test')
    observed_contexts = []
    allow(OrganizationInvitationMailer).to receive(:with).and_wrap_original do |original, **params|
      observed_contexts << [Current.organization.id,
                            ActiveRecord::Base.connection.select_value('SELECT app.current_organization_id()'),
                            params.fetch(:email)]
      original.call(**params)
    end

    connection_ids = []
    ActiveRecord::Base.connection_pool.with_connection do |connection|
      connection_ids << connection.object_id
      described_class.perform_now(first_organization_id, first_invitation.id)
      connection_ids << ActiveRecord::Base.connection.object_id
      described_class.perform_now(second_organization_id, second_invitation.id)
      connection_ids << ActiveRecord::Base.connection.object_id
    end

    expect([connection_ids.uniq, observed_contexts, current_database_tenant_context])
      .to eq([[connection_ids.first],
              [[first_organization_id, first_organization_id, 'first@example.test'],
               [second_organization_id, second_organization_id, 'second@example.test']],
              [nil, nil, nil, nil, nil]])
  end

  it 'discards permanently corrupted token ciphertext without retrying or logging secrets' do
    owner = create_tenant_user
    organization_id = create_tenant_organization(owner)
    invitation = create_tenant_invitation(organization_id, owner, email: 'corrupt@example.test')
    TenantContext.with_authenticated_user(owner) do
      TenantContext.with_organization(organization_id) do
        invitation.update!(delivery_token_ciphertext: 'corrupt-ciphertext')
      end
    end
    log_output = StringIO.new
    previous_logger = Rails.logger
    Rails.logger = Logger.new(log_output)

    expect { described_class.perform_now(organization_id, invitation.id) }.not_to raise_error
    expect([ActionMailer::Base.deliveries.size, log_output.string.include?('corrupt-ciphertext'),
            log_output.string.include?('job_discarded'), current_database_tenant_context])
      .to eq([0, false, true, [nil, nil, nil, nil, nil]])
  ensure
    Rails.logger = previous_logger if previous_logger
  end

  it 'delivers only once when duplicate executions overlap' do
    owner = create_tenant_user
    organization_id = create_tenant_organization(owner)
    invitation = create_tenant_invitation(organization_id, owner, email: 'concurrent@example.test')
    delivery_started = Queue.new
    allow_delivery_to_finish = Queue.new
    second_job_started = Queue.new
    deliveries = 0
    deliveries_lock = Mutex.new
    mailer_delivery = double
    mail_message = double
    allow(OrganizationInvitationMailer).to receive(:with).and_return(mailer_delivery)
    allow(mailer_delivery).to receive(:invite).and_return(mail_message)
    allow(mail_message).to receive(:deliver_now) do
      first_delivery = deliveries_lock.synchronize do
        deliveries += 1
        deliveries == 1
      end
      if first_delivery
        delivery_started << true
        allow_delivery_to_finish.pop
      end
    end
    outcomes = Queue.new
    first_thread = Thread.new do
      described_class.perform_now(organization_id, invitation.id)
      outcomes << :complete
    rescue StandardError => e
      outcomes << e
    end
    delivery_started.pop
    second_thread = Thread.new do
      second_job_started << true
      described_class.perform_now(organization_id, invitation.id)
      outcomes << :complete
    rescue StandardError => e
      outcomes << e
    end
    second_job_started.pop
    allow_delivery_to_finish << true
    [first_thread, second_thread].each(&:join)
    stored_invitation = find_tenant_invitation(organization_id, owner, invitation.id)

    expect(2.times.map { outcomes.pop }).to eq(%i[complete complete])
    expect([deliveries, stored_invitation.delivery_sent_at.present?, stored_invitation.delivery_token_ciphertext])
      .to eq([1, true, nil])
  end

  it 'logs Sidekiq retries with a single bounded retry policy' do
    expect([Sidekiq.default_job_options['retry'],
            described_class.enqueue_after_transaction_commit,
            EmailVerificationDeliveryJob.enqueue_after_transaction_commit]).to eq([10, true, true])
  end

  private

  def current_database_tenant_context
    connection = ActiveRecord::Base.connection
    [Current.user, Current.organization, Current.membership,
     connection.select_value("SELECT NULLIF(current_setting('app.current_organization_id', true), '')"),
     connection.select_value("SELECT NULLIF(current_setting('app.context_kind', true), '')")]
  end
end
