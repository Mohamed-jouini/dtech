<?php
declare(strict_types=1);

namespace OCA\CabinetTheme\AppInfo;

use OCA\CabinetTheme\Listener\ThemeListener;
use OCP\AppFramework\App;
use OCP\AppFramework\Bootstrap\IBootContext;
use OCP\AppFramework\Bootstrap\IBootstrap;
use OCP\AppFramework\Bootstrap\IRegistrationContext;
use OCP\AppFramework\Http\Events\BeforeLoginTemplateRenderedEvent;
use OCP\AppFramework\Http\Events\BeforeTemplateRenderedEvent;

class Application extends App implements IBootstrap {
    public const APP_ID = 'cabinettheme';

    public function __construct() {
        parent::__construct(self::APP_ID);
    }

    public function register(IRegistrationContext $context): void {
        // pages d'une session authentifiee
        $context->registerEventListener(BeforeTemplateRenderedEvent::class, ThemeListener::class);
        // page de connexion
        $context->registerEventListener(BeforeLoginTemplateRenderedEvent::class, ThemeListener::class);
    }

    public function boot(IBootContext $context): void {}
}
