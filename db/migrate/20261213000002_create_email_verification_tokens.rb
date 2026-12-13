# frozen_string_literal: true

class CreateEmailVerificationTokens < ActiveRecord::Migration[7.2]
  def up
    create_table :email_verification_tokens, id: :uuid do |t|
      t.references :user, null: false, type: :uuid, foreign_key: true, index: false
      t.binary :token_digest, null: false
      t.datetime :expires_at, null: false
      t.datetime :used_at
      t.timestamps
    end

    add_index :email_verification_tokens, :token_digest, unique: true
    add_index :email_verification_tokens, %i[user_id expires_at]
    add_check_constraint :email_verification_tokens, 'octet_length(token_digest) = 32',
                         name: 'email_verification_tokens_digest_length'

    execute <<~SQL
      UPDATE users
      SET email_verified_at = created_at
      WHERE email_verified_at IS NULL
    SQL

    execute 'GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.email_verification_tokens TO app_runtime'
  end

  def down
    drop_table :email_verification_tokens
  end
end
