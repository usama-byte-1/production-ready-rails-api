# frozen_string_literal: true

class CreateIdentityAndTenantCore < ActiveRecord::Migration[7.2]
  def change
    enable_extension 'pgcrypto'

    create_table :users, id: :uuid do |t|
      t.string :email, null: false
      t.string :password_digest, null: false
      t.datetime :email_verified_at
      t.string :status, null: false, default: 'active'
      t.timestamps
    end
    add_index :users, :email, unique: true
    add_check_constraint :users, 'email = lower(email)', name: 'users_email_normalized'
    add_check_constraint :users, "status IN ('active', 'suspended')", name: 'users_status_valid'

    create_table :sessions, id: :uuid do |t|
      t.references :user, null: false, type: :uuid, foreign_key: true
      t.datetime :revoked_at
      t.datetime :reuse_detected_at
      t.timestamps
    end
    add_index :sessions, %i[id user_id], unique: true

    create_table :access_tokens, id: :uuid do |t|
      t.references :user, null: false, type: :uuid
      t.references :session, null: false, type: :uuid
      t.binary :token_digest, null: false
      t.datetime :expires_at, null: false
      t.datetime :revoked_at
      t.datetime :last_used_at
      t.timestamps
    end
    add_index :access_tokens, :token_digest, unique: true
    add_index :access_tokens, %i[user_id expires_at]
    add_foreign_key :access_tokens, :users
    add_foreign_key :access_tokens, :sessions, column: %i[session_id user_id], primary_key: %i[id user_id]
    add_check_constraint :access_tokens, 'octet_length(token_digest) = 32', name: 'access_tokens_digest_length'

    create_table :refresh_tokens, id: :uuid do |t|
      t.references :session, null: false, type: :uuid, foreign_key: true
      t.binary :token_digest, null: false
      t.datetime :expires_at, null: false
      t.datetime :consumed_at
      t.datetime :revoked_at
      t.uuid :replaced_by_id
      t.timestamps
    end
    add_index :refresh_tokens, :token_digest, unique: true
    add_index :refresh_tokens, %i[session_id expires_at]
    add_foreign_key :refresh_tokens, :refresh_tokens, column: :replaced_by_id
    add_check_constraint :refresh_tokens, 'octet_length(token_digest) = 32', name: 'refresh_tokens_digest_length'

    create_table :password_reset_tokens, id: :uuid do |t|
      t.references :user, null: false, type: :uuid, foreign_key: true
      t.binary :token_digest, null: false
      t.datetime :expires_at, null: false
      t.datetime :used_at
      t.timestamps
    end
    add_index :password_reset_tokens, :token_digest, unique: true
    add_index :password_reset_tokens, %i[user_id expires_at]
    add_check_constraint :password_reset_tokens, 'octet_length(token_digest) = 32',
                         name: 'password_reset_tokens_digest_length'

    create_table :organizations, id: :uuid do |t|
      t.string :name, null: false
      t.string :slug, null: false
      t.string :plan, null: false, default: 'free'
      t.string :status, null: false, default: 'active'
      t.timestamps
    end
    add_index :organizations, :slug, unique: true
    add_check_constraint :organizations, "status IN ('active', 'suspended', 'archived')",
                         name: 'organizations_status_valid'

    create_table :memberships, id: :uuid do |t|
      t.references :organization, null: false, type: :uuid, foreign_key: true
      t.references :user, null: false, type: :uuid, foreign_key: true
      t.string :role, null: false
      t.string :state, null: false, default: 'active'
      t.timestamps
    end
    add_index :memberships, %i[organization_id user_id], unique: true
    add_index :memberships, %i[organization_id id], unique: true
    add_index :memberships, %i[user_id state]
    add_check_constraint :memberships, "role IN ('owner', 'admin', 'member', 'viewer')", name: 'memberships_role_valid'
    add_check_constraint :memberships, "state IN ('active', 'suspended', 'removed')", name: 'memberships_state_valid'

    create_table :organization_invitations, id: :uuid do |t|
      t.references :organization, null: false, type: :uuid, foreign_key: true
      t.string :email, null: false
      t.string :role, null: false
      t.binary :token_digest, null: false
      t.string :status, null: false, default: 'pending'
      t.uuid :invited_by_membership_id, null: false
      t.datetime :expires_at, null: false
      t.datetime :accepted_at
      t.datetime :revoked_at
      t.timestamps
    end
    add_index :organization_invitations, :token_digest, unique: true
    add_index :organization_invitations, %i[organization_id email], unique: true,
                                                                    where: "status = 'pending'",
                                                                    name: 'index_pending_invitations_on_org_and_email'
    add_index :organization_invitations, :expires_at
    add_foreign_key :organization_invitations, :memberships,
                    column: %i[organization_id invited_by_membership_id], primary_key: %i[organization_id id]
    add_check_constraint :organization_invitations, 'email = lower(email)', name: 'invitations_email_normalized'
    add_check_constraint :organization_invitations, "role IN ('admin', 'member', 'viewer')",
                         name: 'invitations_role_valid'
    add_check_constraint :organization_invitations, "status IN ('pending', 'accepted', 'revoked', 'expired')",
                         name: 'invitations_status_valid'
    add_check_constraint :organization_invitations, 'octet_length(token_digest) = 32', name: 'invitations_digest_length'

    create_table :projects, id: :uuid do |t|
      t.references :organization, null: false, type: :uuid, foreign_key: true
      t.uuid :created_by_membership_id, null: false
      t.string :name, null: false
      t.text :description
      t.string :status, null: false, default: 'active'
      t.timestamps
    end
    add_index :projects, %i[organization_id created_at]
    add_index :projects, %i[organization_id status]
    add_foreign_key :projects, :memberships,
                    column: %i[organization_id created_by_membership_id], primary_key: %i[organization_id id]
    add_check_constraint :projects, "status IN ('active', 'archived')", name: 'projects_status_valid'
  end
end
