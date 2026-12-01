# frozen_string_literal: true

# C1 + C2 + C7: the items routes on the injected store (Golden.runtime.store).
class ItemsController < ApplicationController
  def index
    limit = Golden.int_param("limit", params[:limit], 20, 1, 100)
    offset = Golden.int_param("offset", params[:offset], 0, 0, 2**31 - 1)
    render json: Golden.page(runtime.store.list(limit, offset), limit, offset)
  end

  def show
    id = Golden.item_id(params[:id])
    item = runtime.store.get(id) or raise Golden::ApiError.not_found("item #{id} not found")
    render json: item.to_h
  end

  def create
    form = ItemForm.new(Golden.json_body(request.raw_post))
    raise Golden::ApiError.invalid(*form.field_errors) unless form.valid?

    render json: runtime.store.create(form.name, form.tags).to_h, status: :created
  end
end
