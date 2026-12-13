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
    end
  end
end
