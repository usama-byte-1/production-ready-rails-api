# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[7.2].define(version: 2026_12_12_000001) do
  create_schema "app"

  # These are extensions that must be enabled in order to support this database
  enable_extension "pgcrypto"
  enable_extension "plpgsql"

  create_table "access_tokens", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "user_id", null: false
    t.uuid "session_id", null: false
    t.binary "token_digest", null: false
    t.datetime "expires_at", null: false
    t.datetime "revoked_at"
    t.datetime "last_used_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["session_id"], name: "index_access_tokens_on_session_id"
    t.index ["token_digest"], name: "index_access_tokens_on_token_digest", unique: true
    t.index ["user_id", "expires_at"], name: "index_access_tokens_on_user_id_and_expires_at"
    t.index ["user_id"], name: "index_access_tokens_on_user_id"
    t.check_constraint "octet_length(token_digest) = 32", name: "access_tokens_digest_length"
  end

  create_table "memberships", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "organization_id", null: false
    t.uuid "user_id", null: false
    t.string "role", null: false
    t.string "state", default: "active", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["organization_id", "id"], name: "index_memberships_on_organization_id_and_id", unique: true
    t.index ["organization_id", "user_id"], name: "index_memberships_on_organization_id_and_user_id", unique: true
    t.index ["organization_id"], name: "index_memberships_on_organization_id"
    t.index ["user_id", "state"], name: "index_memberships_on_user_id_and_state"
    t.index ["user_id"], name: "index_memberships_on_user_id"
    t.check_constraint "role::text = ANY (ARRAY['owner'::character varying, 'admin'::character varying, 'member'::character varying, 'viewer'::character varying]::text[])", name: "memberships_role_valid"
    t.check_constraint "state::text = ANY (ARRAY['active'::character varying, 'suspended'::character varying, 'removed'::character varying]::text[])", name: "memberships_state_valid"
  end

  create_table "organization_invitations", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "organization_id", null: false
    t.string "email", null: false
    t.string "role", null: false
    t.binary "token_digest", null: false
    t.string "status", default: "pending", null: false
    t.uuid "invited_by_membership_id", null: false
    t.datetime "expires_at", null: false
    t.datetime "accepted_at"
    t.datetime "revoked_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["expires_at"], name: "index_organization_invitations_on_expires_at"
    t.index ["organization_id", "email"], name: "index_pending_invitations_on_org_and_email", unique: true, where: "((status)::text = 'pending'::text)"
    t.index ["organization_id"], name: "index_organization_invitations_on_organization_id"
    t.index ["token_digest"], name: "index_organization_invitations_on_token_digest", unique: true
    t.check_constraint "email::text = lower(email::text)", name: "invitations_email_normalized"
    t.check_constraint "octet_length(token_digest) = 32", name: "invitations_digest_length"
    t.check_constraint "role::text = ANY (ARRAY['admin'::character varying, 'member'::character varying, 'viewer'::character varying]::text[])", name: "invitations_role_valid"
    t.check_constraint "status::text = ANY (ARRAY['pending'::character varying, 'accepted'::character varying, 'revoked'::character varying, 'expired'::character varying]::text[])", name: "invitations_status_valid"
  end

  create_table "organizations", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "name", null: false
    t.string "slug", null: false
    t.string "plan", default: "free", null: false
    t.string "status", default: "active", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["slug"], name: "index_organizations_on_slug", unique: true
    t.check_constraint "status::text = ANY (ARRAY['active'::character varying, 'suspended'::character varying, 'archived'::character varying]::text[])", name: "organizations_status_valid"
  end

  create_table "password_reset_tokens", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "user_id", null: false
    t.binary "token_digest", null: false
    t.datetime "expires_at", null: false
    t.datetime "used_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["token_digest"], name: "index_password_reset_tokens_on_token_digest", unique: true
    t.index ["user_id", "expires_at"], name: "index_password_reset_tokens_on_user_id_and_expires_at"
    t.index ["user_id"], name: "index_password_reset_tokens_on_user_id"
    t.check_constraint "octet_length(token_digest) = 32", name: "password_reset_tokens_digest_length"
  end

  create_table "projects", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "organization_id", null: false
    t.uuid "created_by_membership_id", null: false
    t.string "name", null: false
    t.text "description"
    t.string "status", default: "active", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["organization_id", "created_at"], name: "index_projects_on_organization_id_and_created_at"
    t.index ["organization_id", "status"], name: "index_projects_on_organization_id_and_status"
    t.index ["organization_id"], name: "index_projects_on_organization_id"
    t.check_constraint "status::text = ANY (ARRAY['active'::character varying, 'archived'::character varying]::text[])", name: "projects_status_valid"
  end

  create_table "refresh_tokens", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "session_id", null: false
    t.binary "token_digest", null: false
    t.datetime "expires_at", null: false
    t.datetime "consumed_at"
    t.datetime "revoked_at"
    t.uuid "replaced_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["session_id", "expires_at"], name: "index_refresh_tokens_on_session_id_and_expires_at"
    t.index ["session_id"], name: "index_refresh_tokens_on_session_id"
    t.index ["token_digest"], name: "index_refresh_tokens_on_token_digest", unique: true
    t.check_constraint "octet_length(token_digest) = 32", name: "refresh_tokens_digest_length"
  end

  create_table "sessions", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "user_id", null: false
    t.datetime "revoked_at"
    t.datetime "reuse_detected_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["id", "user_id"], name: "index_sessions_on_id_and_user_id", unique: true
    t.index ["user_id"], name: "index_sessions_on_user_id"
  end

  create_table "users", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "email", null: false
    t.string "password_digest", null: false
    t.datetime "email_verified_at"
    t.string "status", default: "active", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["email"], name: "index_users_on_email", unique: true
    t.check_constraint "email::text = lower(email::text)", name: "users_email_normalized"
    t.check_constraint "status::text = ANY (ARRAY['active'::character varying, 'suspended'::character varying]::text[])", name: "users_status_valid"
  end

  add_foreign_key "access_tokens", "sessions", column: ["session_id", "user_id"], primary_key: ["id", "user_id"]
  add_foreign_key "access_tokens", "users"
  add_foreign_key "memberships", "organizations"
  add_foreign_key "memberships", "users"
  add_foreign_key "organization_invitations", "memberships", column: ["organization_id", "invited_by_membership_id"], primary_key: ["organization_id", "id"]
  add_foreign_key "organization_invitations", "organizations"
  add_foreign_key "password_reset_tokens", "users"
  add_foreign_key "projects", "memberships", column: ["organization_id", "created_by_membership_id"], primary_key: ["organization_id", "id"]
  add_foreign_key "projects", "organizations"
  add_foreign_key "refresh_tokens", "refresh_tokens", column: "replaced_by_id"
  add_foreign_key "refresh_tokens", "sessions"
  add_foreign_key "sessions", "users"
end
