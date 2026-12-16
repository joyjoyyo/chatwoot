class Public::Api::V1::Inboxes::ConversationsController < Public::Api::V1::InboxesController
  include Events::Types
  helper_method :public_merchant_attributes
  before_action :set_conversation, only: [:toggle_typing, :update_last_seen, :show, :toggle_status]

  def index
    @conversations = share_contact_history? ? @contact.conversations : @contact_inbox.conversations
  end

  def show; end

  def create
    attributes = conversation_params
    merchant_id = attributes.dig(:custom_attributes, :merchant_id) if merchant_inbox?
    return render json: { error: 'Invalid merchant_id' }, status: :unprocessable_entity unless merchant_id.nil? || valid_merchant_id?(merchant_id)

    @conversation = ConversationBuilder.new(params: attributes, contact_inbox: @contact_inbox).perform(merchant_id: merchant_id)
  end

  def toggle_status
    # Check if the conversation is already resolved to prevent redundant operations
    return if @conversation.resolved?

    # Assign the conversation's contact as the resolver
    # This step attributes the resolution action to the contact involved in the conversation
    # If this assignment is not made, the system implicitly becomes the resolver by default
    Current.contact = @conversation.contact

    # Update the conversation's status to 'resolved' to reflect its closure
    @conversation.status = :resolved
    @conversation.save!
  end

  def toggle_typing
    case params[:typing_status]
    when 'on'
      trigger_typing_event(CONVERSATION_TYPING_ON)
    when 'off'
      trigger_typing_event(CONVERSATION_TYPING_OFF)
    end
    head :ok
  end

  def update_last_seen
    @conversation.contact_last_seen_at = DateTime.now.utc
    @conversation.save!
    ::Conversations::UpdateMessageStatusJob.perform_later(@conversation.id, @conversation.contact_last_seen_at)
    head :ok
  end

  private

  def set_conversation
    scope = share_contact_history? ? @contact_inbox.contact.conversations : @contact_inbox.conversations
    @conversation = scope.find_by!(display_id: params[:id])
  end

  def share_contact_history?
    @contact_inbox.hmac_verified? && !merchant_inbox?
  end

  def merchant_inbox?
    @contact_inbox.inbox_id.to_s == ENV['CARDTRUST_INBOX_ID']
  end

  def valid_merchant_id?(value)
    /\A[1-9]\d*\z/.match?(value.to_s)
  end

  def public_merchant_attributes(conversation)
    return unless merchant_inbox? && conversation.contact_inbox_id == @contact_inbox.id

    attributes = conversation.custom_attributes
    return unless attributes.is_a?(Hash) && valid_merchant_id?(attributes['merchant_id'])

    attributes.slice('merchant_name', 'avatar').select { |_, value| value.is_a?(String) }
              .merge('merchant_id' => attributes['merchant_id'])
  end

  def trigger_typing_event(event)
    Rails.configuration.dispatcher.dispatch(event, Time.zone.now, conversation: @conversation, user: @conversation.contact)
  end

  def conversation_params
    params.permit(custom_attributes: {})
  end
end
