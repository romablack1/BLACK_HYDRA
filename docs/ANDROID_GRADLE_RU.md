# Android Gradle параметры BLACK HYDRA 1.2.0

`flutter create` генерирует `android/app/build.gradle.kts` (или Groovy-эквивалент) в зависимости от версии шаблона Flutter. Поэтому проект хранит точные значения и применяет их скриптами `prepare-platforms.ps1` / `prepare-platforms.sh`, а не подменяет динамический generated-файл статической копией.

Фрагмент итогового `defaultConfig`: 

```kotlin
defaultConfig {
    applicationId = "com.blackhydra.black_hydra"
    minSdk = 24
    targetSdk = 35
}
```

Проверяй файл после запуска `scripts/prepare-platforms.ps1`. Скрипт изменяет только `minSdk` и `targetSdk` сгенерированного Flutter файла; версии Android Gradle Plugin и Kotlin plugin остаются совместимыми с установленным Flutter SDK. Android Gradle Plugin / Kotlin Gradle plugin версии остаются теми, которые генерирует установленный Flutter SDK. Это снижает риск конфликта с конкретной версией Flutter.
