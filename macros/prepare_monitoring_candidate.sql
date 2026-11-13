{% macro validate_monitoring_candidate() %}
    {% set schema_prefix = 'retail_candidate_' %}
    {% set candidate = target.schema %}
    {% set suffix = candidate[schema_prefix | length:] %}
    {% set hex_chars = '0123456789abcdef' %}
    {% if target.catalog != 'workspace' or not candidate.startswith(schema_prefix) or suffix | length != 12 %}
        {{ exceptions.raise_compiler_error('Candidate target must use workspace.retail_candidate_<12 hex characters>') }}
    {% endif %}
    {% for char in suffix %}
        {% if char not in hex_chars %}
            {{ exceptions.raise_compiler_error('Candidate schema suffix must be lowercase hexadecimal') }}
        {% endif %}
    {% endfor %}
{% endmacro %}

{% macro prepare_monitoring_candidate() %}
    {% do validate_monitoring_candidate() %}
    {% set raw_schema = target.schema ~ '_raw' %}
    {% set catalog = adapter.quote(target.catalog) %}
    {% set quoted_raw = adapter.quote(raw_schema) %}
    {% do run_query('create schema if not exists ' ~ catalog ~ '.' ~ quoted_raw) %}
    {% for table_name in ['customers', 'products', 'orders', 'order_lines', 'fulfilments'] %}
        {% set table = adapter.quote(table_name) %}
        {% set clone_sql = 'create table ' ~ catalog ~ '.' ~ quoted_raw ~ '.' ~ table ~
            ' deep clone ' ~ catalog ~ '.' ~ adapter.quote('retail_raw') ~ '.' ~ table %}
        {% do run_query(clone_sql) %}
        {{ log('Created candidate snapshot for ' ~ table_name, info=true) }}
    {% endfor %}
    {{ log('Candidate source snapshots are in ' ~ raw_schema, info=true) }}
{% endmacro %}

{% macro verify_monitoring_candidate() %}
    {% do validate_monitoring_candidate() %}
    {% set catalog = adapter.quote(target.catalog) %}
    {% set raw = adapter.quote(target.schema ~ '_raw') %}
    {% for table_name in ['customers', 'products', 'orders', 'order_lines', 'fulfilments'] %}
        {% set result = run_query('select count(*) from ' ~ catalog ~ '.' ~ raw ~ '.' ~ adapter.quote(table_name)) %}
        {{ log('Candidate ' ~ table_name ~ ' rows: ' ~ result.columns[0].values()[0], info=true) }}
    {% endfor %}
{% endmacro %}
