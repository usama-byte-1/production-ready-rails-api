# frozen_string_literal: true

Rails.application.routes.draw do
  get '/health', to: 'health#show'

  namespace :api do
    namespace :v1 do
      post 'auth/register', to: 'authentication#register'
      post 'auth/login', to: 'authentication#login'
      post 'auth/refresh', to: 'authentication#refresh'
      post 'auth/email-verification', to: 'email_verifications#create'
      post 'auth/email-verification/confirm', to: 'email_verifications#confirm'
      post 'auth/password-reset', to: 'authentication#request_password_reset'
      post 'auth/password-reset/confirm', to: 'authentication#reset_password'
      get 'auth/me', to: 'authentication#me'
      delete 'auth/logout', to: 'authentication#logout'

      get 'organizations', to: 'organizations#index'
      post 'organizations', to: 'organizations#create'
      get 'organizations/:organization_id', to: 'organizations#show'
      patch 'organizations/:organization_id', to: 'organizations#update'
      delete 'organizations/:organization_id', to: 'organizations#destroy'
      get 'organizations/:organization_id/memberships', to: 'memberships#index'
      get 'organizations/:organization_id/memberships/:id', to: 'memberships#show'
      patch 'organizations/:organization_id/memberships/:id', to: 'memberships#update'
      delete 'organizations/:organization_id/memberships/:id', to: 'memberships#destroy'
      post 'organizations/:organization_id/memberships/:id/transfer_ownership', to: 'memberships#transfer_ownership'

      get 'organizations/:organization_id/invitations', to: 'organization_invitations#index'
      post 'organizations/:organization_id/invitations', to: 'organization_invitations#create'
      get 'organizations/:organization_id/invitations/:id', to: 'organization_invitations#show'
      post 'organizations/:organization_id/invitations/:id/resend', to: 'organization_invitations#resend'
      post 'organizations/:organization_id/invitations/:id/revoke', to: 'organization_invitations#revoke'
      post 'organization-invitations/accept', to: 'organization_invitations#accept'

      get 'organizations/:organization_id/projects', to: 'projects#index'
      post 'organizations/:organization_id/projects', to: 'projects#create'
      get 'organizations/:organization_id/projects/:id', to: 'projects#show'
      patch 'organizations/:organization_id/projects/:id', to: 'projects#update'
      delete 'organizations/:organization_id/projects/:id', to: 'projects#destroy'
    end
  end
end
