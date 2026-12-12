# frozen_string_literal: true

class EnforceRefreshTokenLineage < ActiveRecord::Migration[7.2]
  def change
    add_index :refresh_tokens, %i[session_id replaced_by_id], unique: true,
                                                              where: 'replaced_by_id IS NOT NULL',
                                                              name: 'index_refresh_tokens_on_session_and_replacement'
  end
end
