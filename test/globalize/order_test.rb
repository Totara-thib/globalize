# encoding: utf-8
require File.expand_path('../../test_helper', __FILE__)

class OrderTest < Minitest::Spec
  describe 'order with fallbacks' do
    before(:each) do
      @previous_backend = I18n.backend
      I18n.pretend_fallbacks
      I18n.backend = BackendWithFallbacks.new

      I18n.locale = :en
      I18n.fallbacks = ::I18n::Locale::Fallbacks.new
      I18n.fallbacks.map('en' => [ 'it' ])

      @first_product = with_locale(:en) { Product.create(:name => 'first') }
      @second_product = with_locale(:it) { Product.create(:name => 'secondo') }
    end

    after(:each) do
      I18n.fallbacks.clear
      I18n.hide_fallbacks
      I18n.backend = @previous_backend
    end

    it "should sort ascendand with a Symbol translated column" do
      assert_equal %w(first secondo), Product.order(:name).map(&:name)
    end

    it "should sort ascendand with a Symbol translated column with a preset selection" do
      assert_equal %w(first secondo), Product.select(:id).order(:name).map(&:name)
    end

    it "should sort ascendand with a Hash translated column" do
      assert_equal %w(first secondo), Product.order({:name => :asc}).map(&:name)
    end

    it "should sort descendand with a Hash translated column" do
      assert_equal %w(secondo first), Product.order({:name => :desc}).map(&:name)
    end

    it "should sort ascendand with a Hash translated column with a preset selection" do
      assert_equal %w(first secondo), Product.select(:id).order({:name => :asc}).map(&:name)
    end

    it "should sort descendand with a Hash translated column with a preset selection" do
      assert_equal %w(secondo first), Product.select(:id).order({:name => :desc}).map(&:name)
    end

    it "should not return products with ID from translations table" do
      with_locale(:fr) { @first_product.update(name: 'premier') }
      premier_product = with_locale(:fr) { Product.order(name: :asc).first }
      assert_equal @first_product.name, premier_product.name, 'products should be the same record as shown by their default name'
      assert_equal @first_product, premier_product, 'returned product records should have the same ID from the products table'
    end

    it "returns each record once when it has a translation in more than one fallback locale" do
      with_locale(:it) { @first_product.update!(name: 'primo') }

      assert_equal [@first_product, @second_product], Product.order(:name).to_a
      assert_equal [@second_product, @first_product], Product.order(name: :desc).to_a
    end

    it "orders by the translation each record shows, not by any fallback's" do
      with_locale(:it) { @first_product.update!(name: 'zzz') }

      assert_equal %w(first secondo), Product.order(:name).map(&:name)
    end

    it "leaves out records without a translation in any fallback locale" do
      with_locale(:fr) { Product.create!(name: 'premier') }

      assert_equal [@first_product, @second_product], Product.order(:name).to_a
      assert_equal %w(first secondo), Product.order(:name).pluck(:name)
    end

    it "orders by a translated column alongside another ordering" do
      with_locale(:it) { @first_product.update!(name: 'primo') }

      assert_equal [@second_product, @first_product], Product.order(:name).reorder(name: :desc).to_a
      assert_equal [@first_product, @second_product], Product.order(:name, :id).to_a
    end

    it "orders a query that also filters on a translated column" do
      with_locale(:it) { @first_product.update!(name: 'primo') }

      assert_equal [@first_product], Product.where(name: 'first').order(:name).to_a
      assert_equal [@first_product], Product.order(:name).where(name: 'first').to_a
    end

    it "plucks each record's translation once" do
      with_locale(:it) { @first_product.update!(name: 'primo') }

      assert_equal %w(first secondo), Product.order(:name).pluck(:name)
      assert_equal [[@first_product.id, 'first'], [@second_product.id, 'secondo']], Product.order(:id).pluck(:id, :name)
    end

    it "falls back past blank translations when the model does" do
      blank = with_locale(:en) { Task.create!(name: '') }
      with_locale(:it) { blank.update!(name: 'aaa') }
      named = with_locale(:en) { Task.create!(name: 'bbb') }

      assert_equal [blank, named], Task.order(:name).to_a
      assert_equal %w(aaa bbb), Task.order(:name).pluck(:name)
    end

    it "doesn't change the relation it orders" do
      relation = Product.all
      relation.order(:name)

      assert_empty relation.joins_values
      assert_empty relation.select_values
    end
  end
end
