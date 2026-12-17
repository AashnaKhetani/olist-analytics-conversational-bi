{% macro map_brazil_region(state_column) %}
    case
        when {{ state_column }} in ('SP', 'RJ', 'MG', 'ES') then 'Southeast'
        when {{ state_column }} in ('PR', 'RS', 'SC') then 'South'
        when {{ state_column }} in ('DF', 'GO', 'MT', 'MS') then 'Center-West'
        when {{ state_column }} in ('AL', 'BA', 'CE', 'MA', 'PB', 'PE', 'PI', 'RN', 'SE') then 'Northeast'
        when {{ state_column }} in ('AC', 'AP', 'AM', 'PA', 'RO', 'RR', 'TO') then 'North'
        else 'Unknown'
    end
{% endmacro %}
