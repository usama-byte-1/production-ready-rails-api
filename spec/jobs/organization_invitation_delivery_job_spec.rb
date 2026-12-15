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

    described_class.new.perform(organization_id, invitation.id)
    first_delivery_count = ActionMailer::Base.deliveries.size
    delivered_token = ActionMailer::Base.deliveries.sole.body.encoded[/#token=(oi_[A-Za-z0-9_-]+)/, 1]
    stored_invitation = find_tenant_invitation(organization_id, owner, invitation.id)
    described_class.new.perform(organization_id, invitation.id)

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

    expect { described_class.new.perform(organization_id, invitation.id) }
      .to raise_error(described_class::DeliveryError) { |error| expect(error.message).not_to include(raw_token) }
    failed_invitation = find_tenant_invitation(organization_id, owner, invitation.id)
    expect([failed_invitation.delivery_token_ciphertext.present?, failed_invitation.delivery_sent_at,
            log_output.string.include?(raw_token)]).to eq([true, nil, false])

    allow(mail_message).to receive(:deliver_now).and_return(true)
    described_class.new.perform(organization_id, invitation.id)
    expect(find_tenant_invitation(organization_id, owner, invitation.id).delivery_token_ciphertext).to be_nil
  ensure
    Rails.logger = previous_logger if previous_logger
  end
end
