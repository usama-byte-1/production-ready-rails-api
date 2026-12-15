# frozen_string_literal: true

class AddInvitationDeliveryStorage < ActiveRecord::Migration[8.1]
  def change
    change_table :organization_invitations, bulk: true do |table|
      table.text :delivery_token_ciphertext
      table.datetime :delivery_sent_at
    end
  end
end
