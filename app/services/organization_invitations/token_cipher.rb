# frozen_string_literal: true

module OrganizationInvitations
  class TokenCipher
    CIPHER = 'aes-256-gcm'
    PURPOSE = 'organization-invitation-delivery-token-v1'

    def self.encrypt(token)
      encryptor.encrypt_and_sign(token, purpose: PURPOSE)
    end

    def self.decrypt(ciphertext)
      encryptor.decrypt_and_verify(ciphertext, purpose: PURPOSE)
    rescue ActiveSupport::MessageEncryptor::InvalidMessage
      raise InvalidCiphertext
    end

    def self.encryptor
      key_length = ActiveSupport::MessageEncryptor.key_len(CIPHER)
      key = Rails.application.key_generator.generate_key(PURPOSE, key_length)
      ActiveSupport::MessageEncryptor.new(key, cipher: CIPHER)
    end
    private_class_method :encryptor

    class InvalidCiphertext < StandardError; end
  end
end
