# frozen_string_literal: true

# C2's body in Rails's idiom: ActiveModel validations (name 1-64 characters, at most 5 tags, each a string).
class ItemForm
  include ActiveModel::Validations

  attr_reader :name, :tags

  validate :shape
  validates :name, length: { in: 1..64 }, if: -> { name.is_a?(String) }
  validates :tags, length: { maximum: 5 }, if: -> { tags.is_a?(Array) }

  def initialize(body)
    @body = body.is_a?(Hash) ? body : nil
    @name = @body&.fetch("name", nil)
    @tags = @body.nil? || @body["tags"].nil? ? [] : @body["tags"]
  end

  # The 422's fields: one per attribute that failed, by its JSON name.
  def field_errors
    errors.attribute_names.map { |attr| { field: attr.to_s, message: errors[attr].first } }
  end

  private

  def shape
    return errors.add(:body, "must be a JSON object") if @body.nil?

    errors.add(:name, "must be a string") unless name.is_a?(String)
    errors.add(:tags, "must be a list of strings") unless tags.is_a?(Array) && tags.all?(String)
  end
end
