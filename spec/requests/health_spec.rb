# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Health check', type: :request do
  it 'reports that the API is available' do
    get '/health'

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq('status' => 'ok')
  end
end
