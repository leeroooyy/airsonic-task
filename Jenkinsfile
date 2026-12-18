def templates() {
    return [
        debian  : 'Linux/debian.pkr.hcl',
        fedora  : 'Linux/fedora.pkr.hcl',
        ubuntu  : 'Linux/ubuntu.pkr.hcl',
        rocky   : 'Linux/rocky.pkr.hcl',
        alma    : 'Linux/alma.pkr.hcl',
        rhel    : 'Linux/rhel.pkr.hcl',
        suse    : 'Linux/suse.pkr.hcl',
        windows : 'Windows/windows.pkr.hcl',
    ]
}

def selectedTemplates() {
    def all = templates()
    switch (params.TARGET) {
        case 'all':       return all
        case 'all-linux': return all.findAll { name, path -> name != 'windows' }
        default:          return all.findAll { name, path -> name == params.TARGET }
    }
}

def withPackerCreds(Closure body) {
    withCredentials([
        usernamePassword(credentialsId: 'aws-packer',
                         usernameVariable: 'PKR_VAR_access_key',
                         passwordVariable: 'PKR_VAR_secret_key'),
        string(credentialsId: 'windows-build-password', variable: 'PKR_VAR_winrm_password'),
    ]) {
        body()
    }
}

def runPacker(String path, String command) {
    def folder = path.substring(0, path.lastIndexOf('/'))
    def file   = path.substring(path.lastIndexOf('/') + 1)
    dir(folder) {
        withPackerCreds {
            sh """#!/bin/bash
                set -euo pipefail
                packer ${command} ${file}
            """
        }
    }
}

def packerBuild(String name) {
    def path   = templates()[name]
    def folder = path.substring(0, path.lastIndexOf('/'))
    def file   = path.substring(path.lastIndexOf('/') + 1)
    dir(folder) {
        withPackerCreds {
            sh """#!/bin/bash
                set -euo pipefail
                packer build -color=false -timestamp-ui ${file} 2>&1 | tee "\${WORKSPACE}/logs/${name}.log"
            """
        }
    }
}

pipeline {
    agent any

    parameters {
        choice(name: 'TARGET',
               choices: ['all-linux', 'all', 'debian', 'fedora', 'ubuntu', 'rocky', 'alma', 'rhel', 'suse', 'windows'],
               description: 'all-linux = усі Linux, all = усі Linux + Windows Server 2025')
        booleanParam(name: 'PUSH_TO_GITHUB', defaultValue: true, description: 'Комітити builds/ami-history.tsv і робити push')
    }

    options {
        skipDefaultCheckout()
        timestamps()
        timeout(time: 4, unit: 'HOURS')
        disableConcurrentBuilds()
    }

    environment {
        CHECKPOINT_DISABLE = '1'
    }

    stages {
        stage('Checkout') {
            steps {
                script {
                    def scmVars = checkout scm
                    env.REPO_URL = scmVars.GIT_URL
                }
                sh 'git log -1 --oneline && packer version && rm -rf logs && mkdir -p logs'
            }
        }

        stage('Packer init') {
            steps {
                script {
                    selectedTemplates().each { name, path -> runPacker(path, 'init') }
                }
            }
        }

        stage('Validate') {
            steps {
                script {
                    selectedTemplates().each { name, path ->
                        catchError(buildResult: 'SUCCESS', stageResult: 'SUCCESS') {
                            runPacker(path, 'fmt -check -diff')
                        }
                        runPacker(path, 'validate')
                    }
                }
            }
        }

        stage('Build') {
            steps {
                script {
                    def branches = [:]
                    selectedTemplates().each { name, path ->
                        branches[name] = { stage(name) { packerBuild(name) } }
                    }
                    branches.failFast = false
                    parallel branches
                }
            }
        }

        stage('Copy to builds/') {
            steps {
                sh '''#!/bin/bash
                    set -euo pipefail
                    shopt -s nullglob
                    mkdir -p builds
                    for f in logs/*.log; do
                      name="$(basename "$f" .log)"
                      ami="$(grep -oE 'eu-north-1: ami-[0-9a-f]+' "$f" | tail -1 | cut -d' ' -f2 || true)"
                      versions="$(grep -oE 'BUILD_SUMMARY [^[:cntrl:]]+' "$f" | grep -v "'$" | tail -1 | cut -d' ' -f2- || true)"
                      if [ -n "$ami" ]; then
                        printf '%s\\tbuild #%s\\t%s\\t%s\\t%s\\n' "$(date '+%Y-%m-%d %H:%M')" "$BUILD_NUMBER" "$name" "$ami" "$versions" \\
                          | tee -a builds/ami-history.tsv
                      fi
                    done
                '''
            }
        }

        stage('Push to GitHub') {
            when { expression { params.PUSH_TO_GITHUB } }
            steps {
                withCredentials([usernamePassword(credentialsId: 'github-token',
                                                  usernameVariable: 'GIT_USER',
                                                  passwordVariable: 'GIT_TOKEN')]) {
                    sh '''#!/bin/bash
                        set -euo pipefail
                        git config user.name  "Jenkins"
                        git config user.email "jenkins@localhost"
                        git add builds/ami-history.tsv 2> /dev/null || true
                        if git diff --cached --quiet; then
                          echo "Нових AMI немає"
                          exit 0
                        fi
                        git commit -m "Jenkins build #${BUILD_NUMBER}: AMI list [skip ci]"
                        AUTH_URL="https://${GIT_USER}:${GIT_TOKEN}@${REPO_URL#https://}"
                        git fetch "$AUTH_URL" main
                        git rebase FETCH_HEAD
                        git push "$AUTH_URL" HEAD:main
                    '''
                }
            }
        }
    }

    post {
        always {
            archiveArtifacts artifacts: 'logs/*.log', allowEmptyArchive: true
        }
    }
}
