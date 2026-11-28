pipeline {
  agent any
  triggers { pollSCM('H/2 * * * *') }
  options {
    disableConcurrentBuilds()
    timeout(time: 30, unit: 'MINUTES')
  }
  parameters {
    choice(name: 'ACTION', choices: ['deploy', 'rollback'], description: 'rollback = go back to the previous version')
    booleanParam(name: 'REQUIRE_APPROVAL', defaultValue: false, description: 'Wait for a click before switching traffic')
  }
  environment {
    PROD = 'root@192.168.0.201'
    APP_DIR = '/opt/devxbd'
  }
  stages {
    stage('Build') {
      when { expression { params.ACTION != 'rollback' } }
      steps {
        script { env.TAG = env.GIT_COMMIT.take(12) }
        sh 'docker build -t devxbd:$TAG .'
      }
    }
    stage('Lint') {
      when { expression { params.ACTION != 'rollback' } }
      steps {
        catchError(buildResult: 'SUCCESS', stageResult: 'UNSTABLE') {
          sh '''
            docker build --target builder -t devxbd-builder:$TAG .
            docker run --rm devxbd-builder:$TAG pnpm lint
          '''
        }
      }
    }
    stage('Smoke test') {
      when { expression { params.ACTION != 'rollback' } }
      steps {
        sh '''
          name=devxbd-smoke-$BUILD_NUMBER
          trap "docker rm -f $name >/dev/null" EXIT
          docker run -d --name $name --health-cmd "wget -qO /dev/null http://127.0.0.1:3000/" --health-interval 3s devxbd:$TAG >/dev/null
          for i in $(seq 1 30); do
            [ "$(docker inspect -f '{{.State.Health.Status}}' $name)" = healthy ] && exit 0
            sleep 2
          done
          docker logs $name
          exit 1
        '''
      }
    }
    stage('Ship to production') {
      steps {
        sshagent(credentials: ['devxbd-deploy']) {
          sh '''
            ssh -o BatchMode=yes $PROD "mkdir -p $APP_DIR/web"
            scp -o BatchMode=yes docker-compose.yml deploy/blue-green.sh $PROD:$APP_DIR/
            scp -o BatchMode=yes web/default.conf $PROD:$APP_DIR/web/
          '''
          script {
            if (params.ACTION != 'rollback') {
              sh '''#!/bin/bash
                set -euo pipefail
                docker save devxbd:$TAG | gzip | ssh -o BatchMode=yes $PROD "gunzip | docker load"
              '''
            }
          }
        }
      }
    }
    stage('Start idle colour') {
      when { expression { params.ACTION != 'rollback' } }
      steps {
        sshagent(credentials: ['devxbd-deploy']) {
          sh 'ssh -o BatchMode=yes $PROD "bash $APP_DIR/blue-green.sh start $TAG"'
        }
      }
    }
    stage('Approve') {
      when { expression { params.REQUIRE_APPROVAL && params.ACTION != 'rollback' } }
      steps { input message: 'Switch live traffic to the new version?' }
    }
    stage('Switch traffic') {
      steps {
        sshagent(credentials: ['devxbd-deploy']) {
          sh 'ssh -o BatchMode=yes $PROD "bash $APP_DIR/blue-green.sh $([ "$ACTION" = rollback ] && echo rollback || echo switch)"'
        }
      }
    }
  }
}
