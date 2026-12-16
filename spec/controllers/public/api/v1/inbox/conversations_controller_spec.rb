require 'rails_helper'

RSpec.describe 'Public Inbox Contact Conversations API', type: :request do
  let!(:api_channel) { create(:channel_api) }
  let!(:contact) { create(:contact) }
  let!(:contact_inbox) { create(:contact_inbox, contact: contact, inbox: api_channel.inbox) }

  describe 'GET /public/api/v1/inboxes/{identifier}/contact/{source_id}/conversations' do
    it 'return the conversations for that contact' do
      create(:conversation, contact_inbox: contact_inbox)
      get "/public/api/v1/inboxes/#{api_channel.identifier}/contacts/#{contact_inbox.source_id}/conversations"

      expect(response).to have_http_status(:success)
      data = response.parsed_body
      expect(data.length).to eq 1
      expect(data.first['uuid']).to eq contact_inbox.conversations.first.uuid
    end

    it 'does not return any private or activity message' do
      conversation = create(:conversation, contact_inbox: contact_inbox)
      create(:message, account: conversation.account, inbox: conversation.inbox, conversation: conversation, content: 'message-1')
      create(:message, account: conversation.account, inbox: conversation.inbox, conversation: conversation, content: 'message-2')
      create(:message, account: conversation.account, inbox: conversation.inbox, conversation: conversation, content: 'private-message-1',
                       private: true)
      create(:message, account: conversation.account, inbox: conversation.inbox, conversation: conversation, content: 'activity-message-1',
                       message_type: :activity)

      get "/public/api/v1/inboxes/#{api_channel.identifier}/contacts/#{contact_inbox.source_id}/conversations"

      expect(response).to have_http_status(:success)
      data = response.parsed_body
      expect(data.length).to eq 1
      expect(data.first['messages'].length).to eq 2
      expect(data.first['messages'].pluck('content')).not_to include('private-message-1')
      expect(data.first['messages'].pluck('message_type')).not_to include('activity')
    end
  end

  describe 'GET /public/api/v1/inboxes/{identifier}/contact/{source_id}/conversations/{conversation_id}' do
    it 'returns the conversation that the contact has access to' do
      conversation = create(:conversation, contact_inbox: contact_inbox)
      create(:message, account: conversation.account, inbox: conversation.inbox, conversation: conversation, content: 'message-1')
      create(:message, account: conversation.account, inbox: conversation.inbox, conversation: conversation, content: 'message-2')

      get "/public/api/v1/inboxes/#{api_channel.identifier}/contacts/#{contact_inbox.source_id}/conversations/#{conversation.display_id}"

      expect(response).to have_http_status(:success)
      data = response.parsed_body
      expect(data['id']).to eq(conversation.display_id)
      expect(data['messages']).to be_a(Array)
      expect(data['messages'].length).to eq(conversation.messages.count)
      expect(data['messages'].pluck('content')).to include(conversation.messages.first.content)
    end
  end

  describe 'POST /public/api/v1/inboxes/{identifier}/contact/{source_id}/conversations/{conversation_id}/toggle_status' do
    it 'resolves the conversation' do
      conversation = create(:conversation, contact_inbox: contact_inbox)
      display_id = conversation.display_id

      post "/public/api/v1/inboxes/#{api_channel.identifier}/contacts/#{contact_inbox.source_id}/conversations/#{display_id}/toggle_status"

      expect(response).to have_http_status(:success)
      expect(conversation.reload).to be_resolved
    end

    it 'does not resolve a conversation that is already resolved' do
      conversation = create(:conversation, contact_inbox: contact_inbox, status: :resolved)
      display_id = conversation.display_id

      post "/public/api/v1/inboxes/#{api_channel.identifier}/contacts/#{contact_inbox.source_id}/conversations/#{display_id}/toggle_status"

      expect(response).to have_http_status(:success)
      expect(Conversation.where(id: conversation.id, status: :resolved).count).to eq(1)
    end
  end

  describe 'POST /public/api/v1/inboxes/{identifier}/contact/{source_id}/conversations' do
    it 'creates a conversation for that contact' do
      post "/public/api/v1/inboxes/#{api_channel.identifier}/contacts/#{contact_inbox.source_id}/conversations"

      expect(response).to have_http_status(:success)
      data = response.parsed_body
      expect(data['id']).not_to be_nil
    end

    it 'creates a conversation with custom attributes but prevents other attributes' do
      post "/public/api/v1/inboxes/#{api_channel.identifier}/contacts/#{contact_inbox.source_id}/conversations",
           params: { custom_attributes: { 'test' => 'test' }, additional_attributes: { 'test' => 'test' } }

      expect(response).to have_http_status(:success)
      data = response.parsed_body
      conversation = api_channel.inbox.conversations.find_by(display_id: data['id'])
      expect(conversation.custom_attributes).to eq('test' => 'test')
      expect(conversation.additional_attributes).to be_empty
    end
  end

  describe 'merchant conversation routing' do
    let(:path) { "/public/api/v1/inboxes/#{api_channel.identifier}/contacts/#{contact_inbox.source_id}/conversations" }
    let(:merchant) { { merchant_id: 42, merchant_name: 'Example store', avatar: 'store.png' } }

    def start_thread(attributes, endpoint = path)
      post endpoint, params: { custom_attributes: attributes }, as: :json
      expect(response).to have_http_status(:success)
      response.parsed_body
    end

    it 'reuses A after opening B, including when the ID changes from a number to a string' do
      with_modified_env CARDTRUST_INBOX_ID: api_channel.inbox.id.to_s do
        first = start_thread(merchant)
        second = start_thread(merchant_id: 43)
        repeated = start_thread(merchant_id: '42')

        expect(first['id']).to be_present
        expect(second['id']).not_to eq(first['id'])
        expect(repeated['uuid']).to eq(first['uuid'])
        expect(repeated['id']).to eq(first['id'])
        expect(contact_inbox.conversations.count).to eq(2)
      end
    end

    it 'keeps separate merchants even in single-conversation mode and preserves the default for requests without a merchant' do
      api_channel.inbox.update!(lock_to_single_conversation: true)
      with_modified_env CARDTRUST_INBOX_ID: api_channel.inbox.id.to_s do
        first = start_thread(merchant)
        second = start_thread(merchant_id: 43)
        expect(second['uuid']).not_to eq(first['uuid'])
        expect(start_thread({})['uuid']).to eq(second['uuid'])
      end
    end

    it 'returns only the stored public merchant fields on create, reuse, list and show' do
      with_modified_env CARDTRUST_INBOX_ID: api_channel.inbox.id.to_s do
        first = start_thread(merchant.merge(internal_note: 'private'))
        repeated = start_thread(merchant.merge(merchant_name: 'Different name'))
        expect(first['custom_attributes']).to eq(merchant.stringify_keys)
        expect(repeated['custom_attributes']).to eq(merchant.stringify_keys)

        get path
        expect(response.parsed_body.first['custom_attributes']).to eq(merchant.stringify_keys)
        get "#{path}/#{first['id']}"
        expect(response.parsed_body['custom_attributes']).to eq(merchant.stringify_keys)
      end
    end

    it 'does not change routing or expose attributes in other inboxes' do
      with_modified_env CARDTRUST_INBOX_ID: '0' do
        first = start_thread(merchant)
        expect(first).not_to have_key('custom_attributes')
        expect(start_thread(merchant)['id']).not_to eq(first['id'])
      end
    end

    it 'does not expose nested data in merchant fields' do
      with_modified_env CARDTRUST_INBOX_ID: api_channel.inbox.id.to_s do
        result = start_thread(merchant_id: 43, avatar: { secret: 'private' })
        expect(result['custom_attributes']).to eq('merchant_id' => 43)
      end
    end

    it 'uses the oldest match without merging duplicates or assigning untagged conversations' do
      first = with_modified_env CARDTRUST_INBOX_ID: nil do
        start_thread({})
        original = start_thread(merchant_id: '42')
        start_thread(merchant)
        original
      end

      with_modified_env CARDTRUST_INBOX_ID: api_channel.inbox.id.to_s do
        expect(start_thread(merchant)['uuid']).to eq(first['uuid'])
        expect(contact_inbox.conversations.count).to eq(3)
      end
    end

    it 'isolates the same merchant across contacts and inboxes, even for an HMAC-verified contact' do
      contact_inbox.update!(hmac_verified: true)
      other = create(:contact_inbox, inbox: api_channel.inbox)
      channel = create(:channel_api, account: api_channel.account)
      elsewhere = create(:contact_inbox, inbox: channel.inbox, contact: contact)

      with_modified_env CARDTRUST_INBOX_ID: api_channel.inbox.id.to_s do
        start_thread(merchant, "/public/api/v1/inboxes/#{api_channel.identifier}/contacts/#{other.source_id}/conversations")
        start_thread(merchant, "/public/api/v1/inboxes/#{channel.identifier}/contacts/#{elsewhere.source_id}/conversations")
        own = start_thread(merchant)
        expect(contact_inbox.conversations.count).to eq(1)
        get path
        expect(response.parsed_body.pluck('uuid')).to eq([own['uuid']])
      end
    end

    it 'rejects an invalid merchant ID instead of accidentally returning another merchant' do
      with_modified_env CARDTRUST_INBOX_ID: api_channel.inbox.id.to_s do
        post path, params: { custom_attributes: { merchant_id: '42abc' } }, as: :json
        expect(response).to have_http_status(:unprocessable_entity)
        expect(contact_inbox.conversations).to be_empty
      end
    end
  end

  describe 'POST /public/api/v1/inboxes/{identifier}/contact/{source_id}/conversations/{conversation_id}/toggle_typing' do
    let!(:conversation) { create(:conversation, contact_inbox: contact_inbox, contact: contact) }
    let(:toggle_typing_path) do
      "/public/api/v1/inboxes/#{api_channel.identifier}/contacts/#{contact_inbox.source_id}/conversations/#{conversation.display_id}/toggle_typing"
    end

    it 'dispatches the correct typing status' do
      allow(Rails.configuration.dispatcher).to receive(:dispatch)
      post toggle_typing_path, params: { typing_status: 'on' }

      expect(response).to have_http_status(:success)
      expect(Rails.configuration.dispatcher).to have_received(:dispatch)
        .with(Conversation::CONVERSATION_TYPING_ON, kind_of(Time), { conversation: conversation, user: contact })
    end
  end

  describe 'POST /public/api/v1/inboxes/{identifier}/contact/{source_id}/conversations/{conversation_id}/update_last_seen' do
    let!(:conversation) { create(:conversation, contact_inbox: contact_inbox, contact: contact) }
    let(:update_last_seen_path) do
      "/public/api/v1/inboxes/#{api_channel.identifier}/contacts/#{contact_inbox.source_id}/conversations/#{conversation.display_id}/update_last_seen"
    end

    it 'updates the last seen of the conversation contact' do
      current_time = DateTime.now.utc
      allow(DateTime).to receive(:now).and_return(current_time)
      contact_last_seen_at = conversation.contact_last_seen_at
      expect(Conversations::UpdateMessageStatusJob).to receive(:perform_later).with(conversation.id, current_time)
      post update_last_seen_path

      expect(response).to have_http_status(:success)
      expect(conversation.reload.contact_last_seen_at).not_to eq contact_last_seen_at
    end
  end
end
