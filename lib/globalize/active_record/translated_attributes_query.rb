require "digest"

module Globalize
  module ActiveRecord
    class TranslatedAttributesWhereChain < ::ActiveRecord::QueryMethods::WhereChain
      def not(opts, *rest)
        if parsed = @scope.clone.parse_translated_conditions(opts)
          @scope.join_translations.where.not(parsed, *rest)
        else
          super
        end
      end
    end

    # A translated column's value as selected for ordering, so that counting
    # the relation can leave it out.
    class TranslatedOrderSelection < Arel::Nodes::As; end

    # A function over a translated column, which pluck casts with the
    # column's type as it would the column itself.
    class TranslatedValue < Arel::Nodes::NamedFunction
      attr_reader :type_caster

      def initialize(name, expressions, type_caster)
        super(name, expressions)
        @type_caster = type_caster
      end
    end

    module TranslatedAttributesQuery
      def where(opts = :chain, *rest)
        if opts == :chain
          TranslatedAttributesWhereChain.new(spawn)
        elsif parsed = parse_translated_conditions(opts)
          join_translations.where(parsed, *rest)
        else
          super
        end
      end

      def having(opts, *rest)
        if parsed = parse_translated_conditions(opts)
          join_translations.having(parsed, *rest)
        else
          super
        end
      end

      def order(opts, *rest)
        relation = spawn
        if respond_to?(:translated_attribute_names) && parsed = relation.send(:parse_translated_order, opts)
          relation.order!(*parsed)
        else
          super
        end
      end

      def reorder(opts, *rest)
        relation = spawn
        if respond_to?(:translated_attribute_names) && parsed = relation.send(:parse_translated_order, opts)
          relation.reorder!(*parsed)
        else
          super
        end
      end

      def group(*columns)
        if respond_to?(:translated_attribute_names) && parsed = parse_translated_columns(columns)
          join_translations super(parsed)
        else
          super
        end
      end

      def select(*columns)
        if respond_to?(:translated_attribute_names) && parsed = parse_translated_columns(columns)
          join_translations super(parsed)
        else
          super
        end
      end

      def exists?(conditions = :none)
        if parsed = parse_translated_conditions(conditions)
          with_translations_in_fallbacks.exists?(parsed)
        else
          super
        end
      end

      def calculate(*args)
        column_name = args[1]
        if args[0].to_s == "count" && column_name.nil? && select_values.any?(TranslatedOrderSelection)
          relation = spawn
          relation.select_values -= relation.select_values.grep(TranslatedOrderSelection)
          relation.select_values -= [arel_table[Arel.star]] if relation.select_values == [arel_table[Arel.star]]
          relation.calculate(*args)
        elsif respond_to?(:translated_attribute_names) && translated_column?(column_name)
          args[1] = translated_column_name(column_name)
          join_translations.calculate(*args)
        else
          super
        end
      end

      def pluck(*column_names)
        if respond_to?(:translated_attribute_names) && joins_values.include?(:translations) && parsed = parse_translated_columns(column_names)
          super(*parsed)
        elsif respond_to?(:translated_attribute_names) && (column_names.flatten & translated_attribute_names).present?
          relation = spawn
          columns = column_names.flatten.map do |column|
            translated_column?(column) ? relation.send(:fallback_translation_value, column) : column
          end
          relation.pluck(*columns)
        else
          super
        end
      end

      def with_translations_in_fallbacks
        with_translations(Globalize.fallbacks)
      end

      def parse_translated_conditions(opts)
        if opts.is_a?(Hash) && respond_to?(:translated_attribute_names) && (keys = opts.symbolize_keys.keys & translated_attribute_names).present?
          opts = opts.dup
          keys.each { |key| opts[translated_column_name(key)] = opts.delete(key) || opts.delete(key.to_s) }
          opts
        end
      end

      def join_translations(relation = self)
        if relation.joins_values.include?(:translations)
          relation
        else
          relation.with_translations_in_fallbacks
        end
      end

      private

      def arel_translated_order_node(column, direction)
        unless translated_column?(column)
          return self.arel_table[column].send(direction)
        end

        # A query that has joined translations, such as to filter on them, is
        # already down to the rows it wants, so order by the joined value.
        if joins_values.include?(:translations)
          value = translation_class.arel_table[column]
          selected = translated_column_name(column)
        else
          value = fallback_translation_value(column)
          selected = TranslatedOrderSelection.new(value, Arel.sql(connection.quote_column_name(column)))
        end

        # Select the value too: Postgres only orders a distinct query by the
        # expressions it selects, and filtering on translations makes it distinct.
        if select_values.empty?
          self.select_values = [arel_table[Arel.star], selected]
        elsif !select_values.include?(selected)
          self.select_values += [selected]
        end

        value.send(direction)
      end

      # The value of a translated column that a record shows: the first one in
      # the current locale's fallbacks that is present. Each fallback locale's
      # translation is joined separately, so every record stays one row.
      def fallback_translation_value(column)
        type = translation_class.type_for_attribute(column)
        # Only text can be empty: comparing other types with '' is an error on
        # some databases.
        blank_as_null = fallbacks_for_empty_translations? &&
          %i[string text].include?(translation_class.columns_hash[column.to_s]&.type)

        values = Globalize.fallbacks.map do |locale|
          value = fallback_translation_table(locale)[column]
          blank_as_null ? TranslatedValue.new("NULLIF", [value, Arel::Nodes.build_quoted("")], type) : value
        end

        require_fallback_translation
        values.one? ? values.first : TranslatedValue.new("COALESCE", values, type)
      end

      # Leave out records with no translation in any fallback locale, as an
      # inner join to them would, so where they sort doesn't depend on how the
      # database orders NULLs.
      def require_fallback_translation
        joined = Globalize.fallbacks.map { |locale| fallback_translation_table(locale)[:locale].not_eq(nil) }
        condition = Arel::Nodes::Grouping.new(joined.inject { |any, other| any.or(other) })
        where!(condition) unless where_clause.send(:predicates).include?(condition)
      end

      def fallback_translation_table(locale)
        # Name the alias after a digest of the locale, not the locale itself:
        # the locale can come from a request, and a digest keeps the name to
        # safe characters and within database identifier limits.
        table = translation_class.arel_table.alias("#{translations_table_name}_#{Digest::SHA256.hexdigest(locale.to_s)[0, 8]}")
        return table if joins_values.any? { |join| join.is_a?(Arel::Nodes::OuterJoin) && join.left == table }

        reflection = reflect_on_association(:translations)
        conditions = Array(reflection.foreign_key).zip(Array(reflection.active_record_primary_key)).map do |foreign_key, primary_key|
          table[foreign_key].eq(arel_table[primary_key])
        end
        conditions << table[:locale].eq(locale.to_s)

        self.joins_values += [Arel::Nodes::OuterJoin.new(table, Arel::Nodes::On.new(Arel::Nodes::And.new(conditions)))]
        table
      end

      def parse_translated_order(opts)
        case opts
        when Hash
          # Do not process nothing unless there is at least a translated column
          # so that the `order` statement will be processed by the original
          # ActiveRecord method
          return nil unless opts.find { |col, dir| translated_column?(col) }

          # Build order arel nodes for translateds and untranslateds statements
          opts.map do |column, direction|
            arel_translated_order_node(column, direction)
          end
        when Symbol
          parse_translated_order({ opts => :asc })
        when Array
          parse_translated_order(Hash[opts.collect { |opt| [opt, :asc] } ])
        else # failsafe returns nothing
          nil
        end
      end

      def parse_translated_columns(columns)
        if columns.is_a?(Array) && (columns.flatten & translated_attribute_names).present?
          columns.flatten.map { |column| translated_column?(column) ? translated_column_name(column) : column }
        end
      end

      def translated_column?(column)
        translated_attribute_names.include?(column)
      end
    end
  end
end
