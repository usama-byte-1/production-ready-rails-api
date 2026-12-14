# frozen_string_literal: true

class HardenAuthenticationSessionAndTokenIntegrity < ActiveRecord::Migration[7.2]
  def up
    remove_check_constraint :users, name: 'users_status_valid'
    add_check_constraint :users, "status IN ('active', 'suspended', 'inactive')", name: 'users_status_valid'

    add_column :sessions, :expires_at, :datetime
    execute "UPDATE sessions SET expires_at = created_at + INTERVAL '90 days'"
    change_column_null :sessions, :expires_at, false
    add_index :sessions, :expires_at

    remove_foreign_key :refresh_tokens, column: :replaced_by_id
    add_index :refresh_tokens, %i[session_id id], unique: true,
                                                  name: 'index_refresh_tokens_on_session_and_id'
    add_foreign_key :refresh_tokens, :refresh_tokens,
                    column: %i[session_id replaced_by_id], primary_key: %i[session_id id],
                    name: 'refresh_tokens_same_session_replacement_fk'
    add_check_constraint :refresh_tokens,
                         <<~SQL.squish,
                           (consumed_at IS NULL) = (replaced_by_id IS NULL)
                           AND (replaced_by_id IS NULL OR replaced_by_id <> id)
                         SQL
                         name: 'refresh_tokens_state_consistent'
  end

  def down
    remove_check_constraint :refresh_tokens, name: 'refresh_tokens_state_consistent'
    remove_foreign_key :refresh_tokens, name: 'refresh_tokens_same_session_replacement_fk'
    remove_index :refresh_tokens, name: 'index_refresh_tokens_on_session_and_id'
    add_foreign_key :refresh_tokens, :refresh_tokens, column: :replaced_by_id
    remove_index :sessions, :expires_at
    remove_column :sessions, :expires_at
    remove_check_constraint :users, name: 'users_status_valid'
    add_check_constraint :users, "status IN ('active', 'suspended')", name: 'users_status_valid'
  end
end
