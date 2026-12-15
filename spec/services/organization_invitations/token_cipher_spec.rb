# frozen_string_literal: true

require 'rails_helper'

RSpec.describe OrganizationInvitations::TokenCipher, type: :service do
  it 'encrypts delivery tokens and verifies ciphertext before decrypting' do
    raw_token = Authentication::TokenIssuer.generate_token('oi_')
    ciphertext = described_class.encrypt(raw_token)

    expect([ciphertext == raw_token, described_class.decrypt(ciphertext)]).to eq([false, raw_token])
  end

  it 'rejects altered ciphertext' do
    ciphertext = described_class.encrypt('oi_sensitive-token')

    expect { described_class.decrypt("#{ciphertext}altered") }.to raise_error(described_class::InvalidCiphertext)
  end
end
