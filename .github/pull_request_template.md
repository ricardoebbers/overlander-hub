Closes #

## O que muda

<!-- Uma ou duas frases: o que a pessoa usuária ou o sistema passa a fazer. -->

## Validação

<!-- Obrigatória. Escolha o que se aplica e apague o resto. -->

### Visual (muda algo na tela)

- [ ] Jornada coberta em `server/e2e/tests/` (desktop e/ou celular).
- [ ] O comentário "Validação visual (e2e)" do CI mostra os screenshots e GIFs desta mudança; links abaixo para os que importam:

<!-- Ex.: ![viagem reordenada](https://raw.githubusercontent.com/.../desktop-viagem-reordenada.png) -->

### Contrato (só backend, nada muda na tela)

- [ ] Contrato afetado: <!-- envelope MQTT, feed do telefone, export da viagem… -->
- [ ] Exemplos em `contracts/examples/` adicionados ou atualizados (válidos e inválidos).
- [ ] Hub e servidor passam no mesmo corpus (`contract_examples_test.exs`, `examples_test.exs`).

## Verificações

- [ ] `mix format --check-formatted`, `mix compile --warnings-as-errors`, `mix credo --strict`, `mix test` no(s) app(s) alterado(s)
- [ ] Nenhum dado real da viagem (rota, lugares, datas, nomes, placa, fotos) em código, testes, screenshots ou texto

## O que ficou de fora ou não foi verificado

<!-- Atalhos conscientes (com issue), riscos, o que não deu para testar. -->
