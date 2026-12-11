#pragma once

/// Бесконечный цикл: печатает JSON «Сейчас играет» в stdout при каждом изменении.
void notchhub_stream(void);

/// Отправляет команду из переменной NOTCHHUB_CMD ("2" — play/pause, "4" — next, "5" — prev, "seek:SEC").
void notchhub_command(void);

/// Global command allowed only when the fresh system owner is the exact
/// expected PID/bundle, after the parent confirms its request is still current.
void notchhub_owned_command(void);
